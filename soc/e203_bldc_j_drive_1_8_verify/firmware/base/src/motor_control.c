#include "motor_control.h"

static int32_t clamp(int32_t x, int32_t lo, int32_t hi)
{
    return x < lo ? lo : x > hi ? hi : x;
}

int mc_target(struct motor *m, uint32_t rpm)
{
    if (rpm < MC_MIN_RPM || rpm > MC_MAX_TARGET) return 0;
    if (m->state == MC_IDLE) {
        m->target = rpm;
        return 1;
    }
    if (m->state != MC_RUN) return 0;
    if (rpm == m->target) return 1;

    /* Keep PI, Hall history and the pending COMMIT intact. The next control
       tick advances the reference from its previous value. */
    m->base = m->reference;
    m->target = rpm;
    uint32_t up = rpm > m->base;
    uint32_t distance = up ? rpm - m->base : m->base - rpm;
    uint32_t rate = up ? MC_UP_STEP : MC_DOWN_STEP;
    m->online_steps = (distance + rate - 1u) / rate;
    m->step = m->stable = 0;
    m->state = MC_RAMP;
    return 1;
}

int mc_request(struct motor *m)
{
    if (m->state != MC_IDLE || !m->target) return 0;
    m->state = MC_CHECK;
    return 1;
}

void mc_begin(struct motor *m, uint32_t now)
{
    if (m->state != MC_CHECK) return;
    m->start_time = now;
    m->demand = MC_INITIAL;
    m->state = MC_STARTUP;
}

void mc_stop(struct motor *m)
{
    enum mc_error keep = m->fault;
    *m = (struct motor){0};
    m->fault = keep;
    m->state = keep ? MC_FAULT : MC_IDLE;
}

void mc_fail(struct motor *m, enum mc_error why)
{
    if (!m->fault) m->fault = why;
    mc_stop(m);
}

int mc_clear(struct motor *m, int hardware_ok)
{
    if (m->state != MC_FAULT || !hardware_ok) return 0;
    m->fault = MC_OK;
    mc_stop(m);
    return 1;
}

int mc_forward(const volatile struct mc_feedback *f, uint32_t seq, uint32_t hall)
{
    /* Measured shaft-end CW, raw CBA: 101 -> 100 -> 110 -> 010 -> 011 -> 001 -> 101. */
    static const uint8_t next[8] = {0,5,3,1,6,4,2,0};
    return hall && hall < 7 && f->hall < 7 && next[f->hall] == hall &&
           seq == ((f->seq + 1u) & 65535u);
}

enum mc_error mc_edge(volatile struct mc_feedback *f, uint32_t seq, uint32_t hall,
                      uint32_t speed, uint32_t ticks, uint32_t now)
{
    if (!mc_forward(f, seq, hall)) return MC_HALL;
    if (now - f->last_edge >= MC_NO_EDGE) return MC_STALL;
    f->seq = seq;
    f->hall = hall;
    f->last_edge = now;
    ++f->edges;
    /* STOP does not reset the IP's speed timer. Discard the first edge
       even if SPEED says valid: the interval could include the last run. */
    if (f->edges == 1) return MC_OK;
    if (speed != 1 || !ticks) return MC_SPEED;
    uint32_t rpm = (1000000000u / MC_PAIRS) / ticks;
    if (!rpm) return MC_SPEED;
    if (rpm > MC_MAX_MEASURED) return MC_OVERSPEED;
    /* Require two neighboring periods within a factor of two for takeover. */
    if (f->rpm && rpm <= 2 * f->rpm && f->rpm <= 2 * rpm)
        f->consecutive = 2;
    else
        f->consecutive = 1;
    f->rpm = rpm;
    return MC_OK;
}

/* PI in Q8 CCR counts. Limit the output around the last acknowledged CCR.
 * Block outward integration at both the absolute and slew limits. */
static void pi(struct motor *m, int32_t applied, int32_t ceiling)
{
    int32_t lo = clamp(applied - MC_SLEW, 0, MC_LIMIT) * MC_Q;
    int32_t hi = clamp(applied + MC_SLEW, 0, ceiling) * MC_Q;
    int32_t e = (int32_t)m->reference - (int32_t)m->rpm;
    int32_t p = MC_KP * e;
    /* Track a falling current ceiling so that lifting it cannot restore an
       accumulated positive drive request. Never push a smaller request up. */
    if (ceiling < MC_LIMIT && p + m->integral > hi)
        m->integral = hi - p;
    int32_t candidate = m->integral + MC_KI_TS * e;
    int32_t u = p + candidate;
    if (!((u > hi && e > 0) || (u < lo && e < 0)))
        m->integral = candidate;
    m->demand = (uint32_t)((clamp(u, lo, hi) + MC_Q/2) / MC_Q);
}

void mc_step_limited(struct motor *m, const struct mc_feedback *f, uint32_t applied,
                     uint32_t now, unsigned limit)
{
    if (m->state != MC_STARTUP && m->state != MC_RAMP && m->state != MC_RUN) return;
    if (limit >= MC_CURRENT_TRIP) { mc_fail(m, MC_CURRENT); return; }
    if (applied > MC_LIMIT) { mc_fail(m, MC_IO); return; }
    if (now - f->last_edge >= MC_NO_EDGE) { mc_fail(m, MC_STALL); return; }
    if (f->rpm > MC_MAX_MEASURED) { mc_fail(m, MC_OVERSPEED); return; }
    /* Base the cap on the last acknowledged CCR, never a queued demand.
       REDUCE uses the existing maximum downward slew, saturating at zero. */
    uint32_t ceiling = MC_LIMIT;
    if (limit != MC_CURRENT_OK) {
        /* Alternating HOLD and REDUCE still indicates continuous limiting.
           Bound it even in RUN, where no reference tracking deadline exists. */
        if (++m->limited_ticks >= MC_LIMIT_TICKS) {
            mc_fail(m, MC_CURRENT);
            return;
        }
        ceiling = applied;
        if (limit == MC_CURRENT_REDUCE)
            ceiling = applied > MC_SLEW ? applied - MC_SLEW : 0;
    } else if (m->limited_ticks) {
        /* First clean interval: allow only one startup increment upward.
           Keep the usual downward correction and PI anti-windup. */
        ceiling = applied + MC_START_STEP;
        if (ceiling > MC_LIMIT) ceiling = MC_LIMIT;
        m->limited_ticks = 0;
    }
    m->rpm = f->rpm;
    m->valid = f->consecutive >= 2 && f->rpm != 0;
    if (m->state == MC_STARTUP) {
        if (now - m->start_time >= MC_START_TIMEOUT) {
            mc_fail(m, MC_START_TIMEOUT_ERR);
        } else if (m->valid) {
            m->base = m->reference = m->rpm < m->target ? m->rpm : m->target;
            m->last_seen = f->edges;
            /* Bumpless handover. Do not integrate or step the reference yet. */
            m->demand = applied < ceiling ? applied : ceiling;
            m->integral = (int32_t)m->demand * MC_Q -
                          MC_KP * ((int32_t)m->reference - (int32_t)m->rpm);
            m->state = MC_RAMP;
        } else if (applied >= MC_START_LIMIT) {
            mc_fail(m, MC_START_LIMITED);
        } else {
            uint32_t next = applied + MC_START_STEP;
            if (next > ceiling) next = ceiling;
            m->demand = next < MC_START_LIMIT ? next : MC_START_LIMIT;
        }
        return;
    }
    if (!m->valid) { mc_fail(m, MC_SPEED); return; }
    if (m->state == MC_RAMP) {
        uint32_t duration = m->online_steps ? m->online_steps : MC_RAMP_STEPS;
        ++m->step;
        if (m->step >= duration) {
            m->reference = m->target;
        } else if (!m->online_steps) {
            /* Startup base is min(measured, target). */
            m->reference = m->base + (m->target - m->base) * m->step / MC_RAMP_STEPS;
        } else if (m->target > m->base) {
            m->reference = m->base + MC_UP_STEP * m->step;
        } else {
            /* step < ceil(distance / rate), so this subtraction cannot wrap. */
            m->reference = m->base - MC_DOWN_STEP * m->step;
        }
        if (m->reference == m->target && f->edges != m->last_seen) {
            uint32_t delta = m->rpm > m->target ? m->rpm - m->target : m->target - m->rpm;
            m->stable = delta * 20u <= m->target ? m->stable + 1u : 0;
            if (m->stable >= 3) m->state = MC_RUN;
        }
        if (m->state != MC_RUN && m->step >= duration + MC_SETTLE_STEPS) {
            mc_fail(m, MC_TRACKING);
            return;
        }
    }
    m->last_seen = f->edges; /* also track fresh samples while at constant speed */
    pi(m, (int32_t)applied, (int32_t)ceiling);
}

void mc_step(struct motor *m, const struct mc_feedback *f, uint32_t applied, uint32_t now)
{
    mc_step_limited(m, f, applied, now, MC_CURRENT_OK);
}
