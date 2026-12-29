/* Offline tests using scripted feedback and an illustrative host model. */
#include <stdio.h>
#include <stdlib.h>
#include "motor_control.h"
#include "adc_units.h"

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #expr); exit(1); \
} } while (0)

static struct motor starting(uint32_t now)
{
    struct motor m = {0};
    CHECK(mc_target(&m, 800));
    CHECK(mc_request(&m) && m.state == MC_CHECK && m.demand == 0);
    mc_begin(&m, now);
    CHECK(m.state == MC_STARTUP && m.demand == MC_INITIAL);
    return m;
}

static void expect_fault(const struct motor *m, enum mc_error reason)
{
    CHECK(m->state == MC_FAULT && m->fault == reason);
    CHECK(!m->target && !m->demand && !m->valid && !m->integral);
}

static void commands(void)
{
    struct motor m = {0};
    CHECK(m.state == MC_IDLE && !mc_request(&m));
    mc_begin(&m, 1);
    CHECK(m.state == MC_IDLE && !m.demand);
    CHECK(!mc_target(&m, 0) && !mc_target(&m, MC_MIN_RPM - 1));
    CHECK(!mc_target(&m, MC_MAX_TARGET + 1));
    CHECK(mc_target(&m, MC_MIN_RPM) && mc_target(&m, MC_MAX_TARGET));
    CHECK(mc_request(&m));
    CHECK(!mc_target(&m, 1200) && m.target == MC_MAX_TARGET);
    mc_stop(&m);                      /* STOP while checking */
    mc_begin(&m, 1);
    CHECK(m.state == MC_IDLE && !m.demand && !mc_request(&m));

    m = starting(0);
    CHECK(!mc_request(&m) && !mc_target(&m, 1200) && m.target == 800);
    mc_stop(&m);
    CHECK(!m.target && !m.demand && m.state == MC_IDLE);
    m = starting(0);
    mc_fail(&m, MC_HW);                /* BREAK */
    mc_fail(&m, MC_IO);                /* preserve the first cause */
    mc_stop(&m);
    CHECK(!mc_target(&m, 800) && !mc_request(&m) && !mc_clear(&m, 0));
    expect_fault(&m, MC_HW);
    CHECK(mc_clear(&m, 1));
    CHECK(m.state == MC_IDLE && !mc_request(&m) && !m.demand);
    CHECK(!mc_clear(&m, 1));
}

static void measurements(void)
{
    /* Fresh baseline after a restart. Exercise sequence and CLINT wrap. */
    uint32_t now = UINT32_MAX - 300;
    struct motor m = starting(now);
    struct mc_feedback f = {2, 65535, 0, now, 0, 0};
    CHECK(mc_edge(&f, 1, 3, 0, 0, now) == MC_HALL);      /* missing edge */
    CHECK(mc_edge(&f, 0, 6, 0, 0, now) == MC_HALL);      /* reverse */
    CHECK(mc_edge(&f, 0, 7, 0, 0, now) == MC_HALL);
    CHECK(mc_edge(&f, 0, 0, 0, 0, now) == MC_HALL);
    CHECK(f.seq == 65535 && !f.edges);
    now += MC_PERIOD;
    /* A stale valid flag and a bogus old interval must both be ignored. */
    CHECK(mc_edge(&f, 0, 3, 1, 1, now) == MC_OK);
    mc_step(&m, &f, MC_INITIAL, now);
    CHECK(f.edges == 1 && !f.rpm && !m.valid && m.state == MC_STARTUP);
    CHECK(m.demand == MC_INITIAL + MC_START_STEP && !m.integral);

    struct mc_feedback first = f;
    CHECK(mc_edge(&first, 1, 1, 2, 0, now + 1) == MC_SPEED);
    first = f;
    CHECK(mc_edge(&first, 1, 1, 1, 0, now + 1) == MC_SPEED);
    first = f;
    CHECK(mc_edge(&first, 1, 1, 1, 100, now + 1) == MC_OVERSPEED);
    first = f;
    CHECK(mc_edge(&first, 1, 1, 1, 312500, now + MC_NO_EDGE) == MC_STALL);

    now += MC_PERIOD;
    CHECK(mc_edge(&f, 1, 1, 1, 1000000, now) == MC_OK);  /* 4 pole pairs, 250 rpm */
    mc_step(&m, &f, m.demand, now);
    CHECK(f.consecutive == 1 && f.rpm == 250 && !m.valid && m.state == MC_STARTUP);
    struct mc_feedback jump = f;
    CHECK(mc_edge(&jump, 2, 5, 1, 312500, now + 122) == MC_OK);
    CHECK(jump.rpm == 800 && jump.consecutive == 1);    /* outlier restarts qualification */
    now += MC_PERIOD;
    CHECK(mc_edge(&f, 2, 5, 1, 1000000, now) == MC_OK);
    mc_step(&m, &f, m.demand, now);
    CHECK(f.edges == 3 && m.valid && m.state == MC_RAMP && m.reference == 250);
    struct motor saved = m;
    mc_stop(&m);
    mc_step(&m, &f, saved.demand, now + MC_PERIOD);
    CHECK(m.state == MC_IDLE && !m.demand && !m.integral);
    m = saved;
    mc_step(&m, &f, m.demand, now + MC_NO_EDGE);
    expect_fault(&m, MC_STALL);
    m = saved;
    mc_step(&m, &jump, m.demand, now + MC_PERIOD);
    expect_fault(&m, MC_SPEED);
}

static void limits(void)
{
    struct mc_feedback f = {1, 1, 0, 0, 0, 0};
    struct motor m = starting(0);
    mc_step(&m, &f, MC_INITIAL, MC_NO_EDGE);
    expect_fault(&m, MC_STALL);
    m = starting(0);
    mc_step(&m, &f, MC_LIMIT + 1, MC_PERIOD);
    expect_fault(&m, MC_IO);
    m = starting(0);
    mc_step(&m, &f, MC_START_LIMIT - 1, MC_PERIOD);
    CHECK(m.demand == MC_START_LIMIT);
    mc_step(&m, &f, MC_START_LIMIT, 2 * MC_PERIOD);
    expect_fault(&m, MC_START_LIMITED);
    m = starting(0);
    f.last_edge = MC_START_TIMEOUT;
    mc_step(&m, &f, MC_INITIAL, MC_START_TIMEOUT);
    expect_fault(&m, MC_START_TIMEOUT_ERR);
}

/* Inject action codes, not amperes. The ADC transfer function and current
 * thresholds are deliberately outside this controller test. */
static void current_governor(void)
{
    struct mc_feedback f = {6, 4, 0, 0, 0, 0};
    struct motor m = starting(0);
    m.demand = 260; /* a requested value may differ from what was applied */
    mc_step_limited(&m, &f, 190, MC_PERIOD, MC_CURRENT_HOLD);
    CHECK(m.state == MC_STARTUP && m.demand == 190);
    mc_step_limited(&m, &f, 190, 2*MC_PERIOD, MC_CURRENT_REDUCE);
    CHECK(m.demand == 190 - MC_SLEW);
    mc_step_limited(&m, &f, 5, 3*MC_PERIOD, MC_CURRENT_REDUCE);
    CHECK(m.demand == 0);
    mc_step_limited(&m, &f, 0, 4*MC_PERIOD, MC_CURRENT_OK);
    CHECK(m.demand == MC_START_STEP);
    mc_step_limited(&m, &f, m.demand, MC_NO_EDGE, MC_CURRENT_HOLD);
    expect_fault(&m, MC_STALL);
    m = starting(0);
    f.last_edge = MC_START_TIMEOUT;
    mc_step_limited(&m, &f, 60, f.last_edge, MC_CURRENT_REDUCE);
    expect_fault(&m, MC_START_TIMEOUT_ERR);
    m = starting(0);
    f.last_edge = MC_PERIOD;
    mc_step_limited(&m, &f, MC_START_LIMIT, MC_PERIOD, MC_CURRENT_HOLD);
    expect_fault(&m, MC_START_LIMITED);

    /* Current takes priority on the exact handover edge. The PI tracks
       the reduced value even when the proportional term is nonzero. */
    m = starting(0);
    f = (struct mc_feedback){6, 4, 3, MC_PERIOD, 900, 2};
    mc_step_limited(&m, &f, 235, MC_PERIOD, MC_CURRENT_REDUCE);
    CHECK(m.state == MC_RAMP && m.demand == 235 - MC_SLEW);
    CHECK(!m.step && m.integral == (235 - MC_SLEW)*MC_Q + 100*MC_KP);
    f.rpm = 800;
    mc_step_limited(&m, &f, 205, 2*MC_PERIOD, MC_CURRENT_HOLD);
    CHECK(m.demand == 205 && m.integral == 205*MC_Q);
    mc_step_limited(&m, &f, 205, 3*MC_PERIOD, MC_CURRENT_REDUCE);
    CHECK(m.demand == 175 && m.integral == 175*MC_Q);
    mc_step_limited(&m, &f, 175, 4*MC_PERIOD, MC_CURRENT_OK);
    CHECK(m.demand == 175 && m.integral == 175*MC_Q);

    for (unsigned state = MC_STARTUP; state <= MC_RUN; ++state) {
        for (unsigned trip = MC_CURRENT_TRIP; trip <= MC_CURRENT_TRIP+1; ++trip) {
            m = starting(0);
            m.state = (enum mc_state)state;
            mc_step_limited(&m, &f, MC_INITIAL, MC_PERIOD, trip);
            expect_fault(&m, MC_CURRENT);
            mc_stop(&m);
            CHECK(!mc_request(&m) && !mc_clear(&m, 0));
            expect_fault(&m, MC_CURRENT);
        }
    }

    /* Complete sweep of acknowledged CCR values under positive speed
       error. A hold does not wind up, and reduction saturates at zero. */
    f.rpm = 780;
    for (unsigned applied = 0; applied <= MC_LIMIT; ++applied) {
        m = starting(0);
        m.state = MC_RUN;
        m.reference = 800;
        m.integral = (int32_t)applied * MC_Q - 20*MC_KP;
        mc_step_limited(&m, &f, applied, MC_PERIOD, MC_CURRENT_HOLD);
        CHECK(m.state == MC_RUN && m.demand == applied);
        CHECK(m.integral == (int32_t)applied * MC_Q - 20*MC_KP);
        mc_step_limited(&m, &f, applied, 2*MC_PERIOD, MC_CURRENT_REDUCE);
        unsigned reduced = applied > MC_SLEW ? applied - MC_SLEW : 0;
        CHECK(m.demand == reduced && m.integral == (int32_t)reduced * MC_Q - 20*MC_KP);
        mc_step_limited(&m, &f, reduced, 3*MC_PERIOD, MC_CURRENT_OK);
        CHECK(m.demand == reduced); /* no rebound from accumulated error */
    }
    f.rpm = 900; /* HOLD never prevents a speed correction downwards. */
    mc_step_limited(&m, &f, m.demand, 4*MC_PERIOD, MC_CURRENT_HOLD);
    CHECK(m.demand == MC_LIMIT - 2*MC_SLEW);

    /* Intermittent limiting must not extend the original tracking deadline. */
    m = starting(0);
    f.rpm = 200;
    for (unsigned k = 0; k <= MC_RAMP_STEPS + MC_SETTLE_STEPS; ++k) {
        f.last_edge = k * MC_PERIOD;
        ++f.edges;
        mc_step_limited(&m, &f, m.demand, f.last_edge, k%2 ? MC_CURRENT_OK : MC_CURRENT_HOLD);
        if (k < MC_RAMP_STEPS + MC_SETTLE_STEPS)
            CHECK(m.state == MC_RAMP && m.demand <= MC_LIMIT);
    }
    expect_fault(&m, MC_TRACKING);
    puts("PASS: synthetic current actions, STARTUP/RAMP/RUN, all CCR codes, deadlines and fault latch");
}

static void persistent_current(void)
{
    /* All active states, including crossings. Never restart the timer on
       a different severity, on PI takeover or on an accepted RPM update. */
    for (unsigned scenario = 0; scenario < 5; ++scenario) {
        struct motor m = starting(0);
        struct mc_feedback f = {6, 4, 0, 0, 0, 0};
        if (scenario == 1 || scenario == 2 || scenario == 4) {
            f.edges = 3; f.consecutive = 2; f.rpm = 800;
            m.state = scenario == 1 ? MC_RAMP : MC_RUN;
            m.reference = m.base = 800;
            m.integral = MC_INITIAL*MC_Q;
        }
        for (unsigned k = 1; k <= MC_LIMIT_TICKS; ++k) {
            f.last_edge = k*MC_PERIOD;
            if (k == MC_LIMIT_TICKS-1) {
                if (scenario == 3) {
                    f.edges = 3; f.consecutive = 2; f.rpm = 200;
                }
                if (scenario == 4) CHECK(mc_target(&m,1200));
            }
            unsigned action = scenario == 0 ? MC_CURRENT_HOLD :
                              scenario == 1 ? MC_CURRENT_REDUCE :
                              k%2 ? MC_CURRENT_HOLD : MC_CURRENT_REDUCE;
            unsigned applied = m.demand;
            mc_step_limited(&m,&f,applied,f.last_edge,action);
            if (k < MC_LIMIT_TICKS) {
                CHECK(m.state != MC_FAULT && m.limited_ticks == k && m.demand <= applied);
                if (k == MC_LIMIT_TICKS-1 && scenario >= 3) CHECK(m.state == MC_RAMP);
            }
        }
        expect_fault(&m,MC_CURRENT);
        CHECK(!m.limited_ticks && !mc_request(&m) && !mc_clear(&m,0));
        CHECK(mc_clear(&m,1) && m.state == MC_IDLE && !m.demand);
    }
    /* A clean read immediately before timeout must reset the counter.
       A sudden RPM drop would otherwise request the full +30 slew. */
    struct motor m = starting(0);
    struct mc_feedback f = {6, 4, 3, 0, 800, 2};
    m.state = MC_RUN; m.reference = 800; m.integral = MC_INITIAL*MC_Q;
    for (unsigned k = 1; k < MC_LIMIT_TICKS; ++k) {
        f.last_edge += MC_PERIOD;
        mc_step_limited(&m,&f,m.demand,f.last_edge,MC_CURRENT_HOLD);
    }
    CHECK(m.demand == MC_INITIAL && m.limited_ticks == MC_LIMIT_TICKS-1);
    f.rpm = 700;
    f.last_edge += MC_PERIOD;
    mc_step_limited(&m,&f,m.demand,f.last_edge,MC_CURRENT_OK);
    CHECK(m.state == MC_RUN && m.demand == MC_INITIAL+MC_START_STEP && !m.limited_ticks);
    CHECK(m.integral == (int32_t)m.demand*MC_Q-100*MC_KP);
    f.rpm = 600;
    f.last_edge += MC_PERIOD;
    mc_step_limited(&m,&f,m.demand,f.last_edge,MC_CURRENT_OK);
    CHECK(m.demand == MC_INITIAL+MC_START_STEP+MC_SLEW);
    mc_step_limited(&m,&f,m.demand,f.last_edge+MC_PERIOD,MC_CURRENT_REDUCE);
    CHECK(m.limited_ticks == 1 && m.demand == MC_INITIAL+MC_START_STEP);
    f.rpm = 900; /* still permit downward corrections on release */
    mc_step_limited(&m,&f,m.demand,f.last_edge+2*MC_PERIOD,MC_CURRENT_OK);
    CHECK(!m.limited_ticks && m.demand == MC_INITIAL+MC_START_STEP-MC_SLEW);
    mc_step_limited(&m,&f,m.demand,f.last_edge+3*MC_PERIOD,MC_CURRENT_HOLD);
    mc_stop(&m);
    CHECK(!m.limited_ticks && !m.demand && m.state == MC_IDLE);
    puts("PASS: persistent current timeout, takeover and retarget continuity, bounded release and reset");
}

static void handover(void)
{
    struct motor m = starting(0);
    struct mc_feedback f = {6, 4, 3, MC_PERIOD, 900, 2};
    /* Speed already exceeds the target. P is nonzero. Use the applied
       450 counts, never the queued 460 or a fresh integration step. */
    m.demand = 460;
    mc_step(&m, &f, 450, MC_PERIOD);
    CHECK(m.state == MC_RAMP && !m.step && m.reference == 800);
    CHECK(m.demand == 450 && m.integral == 450 * MC_Q + 100 * MC_KP);
    int32_t held = m.integral;
    f.rpm = 300;
    mc_step(&m, &f, 450, 2 * MC_PERIOD);
    CHECK(m.demand == 450 + MC_SLEW && m.integral == held);
    m.integral = MC_LIMIT * MC_Q;
    mc_step(&m, &f, MC_LIMIT, 3 * MC_PERIOD);
    CHECK(m.demand == MC_LIMIT && m.integral == MC_LIMIT * MC_Q);
    f.rpm = 1000;
    m.integral = 0;
    mc_step(&m, &f, 0, 4 * MC_PERIOD);
    CHECK(!m.demand && !m.integral);
    mc_step(&m, &f, 450, 5 * MC_PERIOD);
    CHECK(m.demand == 450 - MC_SLEW && !m.integral);
}

/* Inject the latest observation of each control interval. No simulated
   torque or motor inertia: this checks the reference and the PI response. */
static void sample(struct motor *m, struct mc_feedback *f, uint32_t rpm)
{
    uint32_t prev = m->demand;
    f->rpm = rpm;
    ++f->edges;
    f->last_edge += MC_PERIOD;
    mc_step(m, f, prev, f->last_edge);
    if (m->state != MC_FAULT) {
        CHECK(m->demand <= MC_LIMIT && m->demand <= prev + MC_SLEW);
        CHECK(m->demand + MC_SLEW >= prev);
    }
}

static void trace(const struct motor *m)
{
    printf("%4u  %-4s  %4u  %4u  %4u\n", (unsigned)m->step,
           m->state == MC_RUN ? "RUN" : "RAMP", (unsigned)m->reference,
           (unsigned)m->rpm, (unsigned)m->demand);
}

static void ramp(void)
{
    struct motor m = starting(0);
    struct mc_feedback f = {6, 4, 3, 0, 200, 2};
    mc_step(&m, &f, 120, MC_PERIOD);
    CHECK(m.state == MC_RAMP && m.demand == 120 && m.reference == 200);
    puts("Synthetic feedback (not motor data)\nstep  mode   REF   RPM   CCR");
    trace(&m);
    for (unsigned k = 1; k <= MC_RAMP_STEPS; ++k) {
        sample(&m, &f, m.reference);
        CHECK(m.state == MC_RAMP && m.reference == 200 + 600 * k / MC_RAMP_STEPS);
        if (k % 75 == 0) trace(&m);
    }
    CHECK(m.stable == 1);
    mc_step(&m, &f, m.demand, f.last_edge + MC_PERIOD); /* same edge */
    CHECK(m.stable == 1 && m.state == MC_RAMP);
    sample(&m, &f, 750);              /* outside +/-5% */
    CHECK(m.stable == 0 && m.state == MC_RAMP);
    sample(&m, &f, 760);
    sample(&m, &f, 840);
    CHECK(m.state == MC_RAMP && m.stable == 2);
    sample(&m, &f, 800);
    CHECK(m.state == MC_RUN && m.reference == 800);
    trace(&m);
    /* Closed-loop corrections continue in RUN. */
    sample(&m, &f, 800);
    uint32_t steady = m.demand;
    int32_t i = m.integral;
    sample(&m, &f, 790);
    CHECK(m.state == MC_RUN && m.demand > steady && m.integral == i + MC_KI_TS * 10);
    sample(&m, &f, 810);
    CHECK(m.demand < steady && m.integral == i);
    mc_stop(&m);
    CHECK(m.state == MC_IDLE && !m.target && !m.integral && !m.demand);

    m = starting(0);
    f = (struct mc_feedback){6, 4, 3, 0, 200, 2};
    mc_step(&m, &f, 120, 0);
    for (unsigned k = 0; k < MC_RAMP_STEPS + MC_SETTLE_STEPS; ++k) {
        CHECK(m.state == MC_RAMP);
        sample(&m, &f, 200);
    }
    expect_fault(&m, MC_TRACKING);
}

/* A live command changes only the ramp plan. In particular the measured
 * speed may differ from the old reference, and PI has already taken over. */
static void change_speed(struct motor *m, uint32_t rpm)
{
    struct motor old = *m;
    CHECK(old.state == MC_RUN && old.reference != rpm && old.integral != 0);
    CHECK(mc_target(m, rpm));
    CHECK(m->state == MC_RAMP && m->target == rpm && !m->step && !m->stable);
    CHECK(m->base == old.reference && m->reference == old.reference);
    CHECK(m->integral == old.integral && m->demand == old.demand);
    CHECK(m->valid && m->rpm == old.rpm);
}

/* Use copies so each timeout starts from the same actual RUN -> RAMP
 * transition as its successful counterpart. Keep fresh but off-target RPM. */
static void tracking_timeout(struct motor m, struct mc_feedback f, unsigned ticks)
{
    uint32_t held = m.reference;
    for (unsigned k = 1; k <= ticks + 200; ++k) {
        CHECK(m.state == MC_RAMP);
        sample(&m, &f, held);
        if (k >= ticks && k < ticks + 200)
            CHECK(m.reference == m.target && m.stable == 0);
    }
    expect_fault(&m, MC_TRACKING);
    CHECK(!mc_target(&m, 800));
}

static void online_commands(void)
{
    struct motor m = starting(0);
    struct mc_feedback f = {6, 4, 3, 0, 200, 2};
    mc_step(&m, &f, 120, 0);
    CHECK(!mc_target(&m, 1200) && m.target == 800);
    for (unsigned k = 1; k <= 300; ++k) {
        sample(&m, &f, m.reference);
        CHECK(m.state == MC_RAMP && m.reference == 200 + 2*k);
    }
    sample(&m, &f, 800);
    sample(&m, &f, 800);
    sample(&m, &f, 792);             /* reference != Hall RPM */
    struct motor old = m;
    CHECK(mc_target(&m, 800));       /* no new ramp for a duplicate in RUN */
    CHECK(!mc_target(&m, 0) && !mc_target(&m, MC_MIN_RPM - 1));
    CHECK(!mc_target(&m, MC_MAX_TARGET + 1));
    CHECK(m.state == MC_RUN && m.target == 800 && m.reference == 800);
    CHECK(m.step == old.step && m.stable == old.stable && m.base == old.base);
    CHECK(m.integral == old.integral && m.demand == old.demand);

    /* Inclusive limits, and a final partial +1 step for an odd delta. */
    struct motor bound = m;
    change_speed(&bound, MC_MIN_RPM);
    bound = m;
    change_speed(&bound, MC_MAX_TARGET);
    bound = m;
    change_speed(&bound, 801);
    mc_step(&bound, &f, m.demand, f.last_edge + MC_PERIOD);
    CHECK(bound.reference == 801 && !bound.stable); /* last RUN edge is stale */
    bound = m;
    struct mc_feedback spare = f;
    change_speed(&bound, 803);
    sample(&bound, &spare, 800);
    CHECK(bound.reference == 802);
    sample(&bound, &spare, 802);
    CHECK(bound.reference == 803 && bound.stable == 1);

    change_speed(&m, 1200);
    tracking_timeout(m, f, 200);
    for (unsigned k = 1; k <= 200; ++k) {
        sample(&m, &f, m.reference);
        CHECK(m.state == MC_RAMP && m.reference == 800 + 2*k);
        CHECK(m.integral == old.integral + (int32_t)k * 2 * MC_KI_TS);
    }
    CHECK(m.stable == 1);
    CHECK(!mc_target(&m, 1200) && !mc_target(&m, 600));
    CHECK(m.target == 1200 && m.step == 200 && m.stable == 1);
    bound = m;
    mc_step(&bound, &f, m.demand, f.last_edge + MC_PERIOD);
    CHECK(bound.stable == 1 && bound.state == MC_RAMP);  /* no fresh edge */
    sample(&m, &f, 1200);
    sample(&m, &f, 1208);
    CHECK(m.state == MC_RUN && m.reference == 1200);

    old = m;
    change_speed(&m, 600);
    tracking_timeout(m, f, 600);    /* longer than the entire startup budget */
    for (unsigned k = 1; k <= 600; ++k) {
        sample(&m, &f, m.reference);
        CHECK(m.state == MC_RAMP && m.reference == 1200 - k);
        CHECK(m.integral == old.integral - (int32_t)k * MC_KI_TS);
        if (k == 350) {
            CHECK(!mc_target(&m, 800) && m.target == 600 && m.step == k);
            bound = m;
            mc_stop(&bound);
            mc_step(&bound, &f, m.demand, f.last_edge + MC_PERIOD);
            CHECK(bound.state == MC_IDLE && !bound.target && !bound.reference);
            CHECK(!bound.integral && !bound.demand && !mc_request(&bound));
            bound = m;
            mc_step(&bound, &f, m.demand, f.last_edge + MC_NO_EDGE);
            expect_fault(&bound, MC_STALL);
        }
    }
    CHECK(m.stable == 1);
    sample(&m, &f, 631);             /* outside +/-5%, restart qualification */
    CHECK(m.stable == 0);
    sample(&m, &f, 570);
    sample(&m, &f, 630);
    CHECK(m.state == MC_RAMP && m.stable == 2);
    sample(&m, &f, 600);
    CHECK(m.state == MC_RUN && m.target == 600 && m.reference == 600);
    puts("PASS: online 800 -> 1200 -> 600, PI continuity, tracking deadlines and STOP");
}

/* Illustrative first-order plant, NOT fitted to the board. Only this test
 * uses floating point. Generate Hall edges from rotor angle so the controller
 * gets TICKS, not a scripted copy of its own reference. Model assumptions:
 * tau=100 ms, steady RPM=max(CCR-30-75,0), one step per CLINT tick. */
static void closed_loop(int online)
{
    static const unsigned next[8] = {0,5,3,1,6,4,2,0};
    static const char *const mode[] = {"IDLE","CHECK","STARTUP","RAMP","RUN","FAULT"};
    struct motor m = starting(0);
    struct mc_feedback f = {1, 1, 0, 0, 0, 0};
    double rpm = 0, sectors = 0;
    const unsigned last = online ? 2300 : 700;
    const char *path = online ? "model_online.csv" : "model.csv";
    FILE *csv = NULL;
#ifdef _MSC_VER
    CHECK(fopen_s(&csv, path, "w") == 0);
#else
    csv = fopen(path, "w");
#endif
    CHECK(csv != NULL);
    fprintf(csv, "time_ms,state,target,reference,model_rpm,hall_rpm,valid,ccr,duty_pct,edges,pi_on,p_q8,i_q8\n");
    for (unsigned k = 0; k <= last; ++k) {
        unsigned applied = m.demand;
        enum mc_state prev = m.state;
        if (k) {
            for (unsigned j = 1; j <= MC_PERIOD; ++j) {
                unsigned now = (k-1) * MC_PERIOD + j;
                /* Approximate loss of 1 us on high-side PWM, separate from friction. */
                const double loss = 30.0 + MC_FULL * MC_DEAD_TICKS / 10000.0;
                double steady = applied > loss ? applied - loss : 0;
                rpm += (steady - rpm) / 3906.25;
                sectors += rpm * (6 * MC_PAIRS) / (60.0 * 39062.5);
                if (sectors >= 1) {
                    sectors -= 1;
                    unsigned ticks = (now - f.last_edge) * 2560u;
                    CHECK(mc_edge(&f, f.seq+1, next[f.hall], f.edges ? 1u : 0u, ticks, now) == MC_OK);
                }
            }
            mc_step(&m, &f, applied, k*MC_PERIOD);
        }
        if (online && k == 700) {
            CHECK(rpm >= 760 && rpm <= 840);
            change_speed(&m, 1200);
        } else if (online && k == 1300) {
            CHECK(rpm >= 1140 && rpm <= 1260);
            change_speed(&m, 600);
        }
        if (k) {
            CHECK(m.demand <= MC_LIMIT && m.demand <= applied + MC_SLEW);
            CHECK(m.demand + MC_SLEW >= applied);
        }
        fprintf(csv, "%.3f,%s,%u,%u,%.3f,%u,%u,%u,%.3f,%u,%u,%d,%d\n",
                k*MC_PERIOD*0.0256, mode[m.state], (unsigned)m.target, (unsigned)m.reference,
                rpm, (unsigned)m.rpm, (unsigned)m.valid, (unsigned)m.demand,
                100.0*m.demand/MC_FULL, (unsigned)f.edges,
                (unsigned)(m.state == MC_RAMP || m.state == MC_RUN),
                (m.state == MC_RAMP || m.state == MC_RUN) ?
                    MC_KP * ((int)m.reference - (int)m.rpm) : 0, (int)m.integral);
        if (!k || m.state != prev || k == last)
            printf("Model %7.1f ms %-7s REF=%u model=%.1f Hall=%u CCR=%u\n",
                   k*MC_PERIOD*0.0256, mode[m.state], (unsigned)m.reference, rpm,
                   (unsigned)m.rpm, (unsigned)m.demand);
        CHECK(m.state != MC_FAULT);
        if (prev == MC_STARTUP && m.state == MC_RAMP)
            CHECK(m.demand == applied && f.edges >= 3);
    }
    CHECK(fclose(csv) == 0);
    if (online)
        CHECK(m.state == MC_RUN && m.target == 600 && rpm >= 570 && rpm <= 630);
    else
        CHECK(m.state == MC_RUN && rpm >= 760 && rpm <= 840);
}

/* Verify the observed CBA order with the real control functions.
 * Edge timing below is synthetic. No board access. */
static void measured_cw(void)
{
    static const uint8_t cw[7] = {5,4,6,2,3,1,5};
    struct mc_feedback f = {5, 23, 0, 0, 0, 0};
    for (unsigned i = 0; i < 6; ++i) {
        CHECK(f.hall == cw[i]);
        for (unsigned h = 0; h < 8; ++h) {
            CHECK(!!mc_forward(&f,24+i,h) == (h == cw[i+1]));
        }
        CHECK(!mc_forward(&f,25+i,cw[i+1]));
        CHECK(mc_edge(&f,24+i,cw[i+1],1,312500,(i+1)*122)==MC_OK);
    }
    CHECK(f.hall==5 && f.seq==29 && f.edges==6);
    CHECK(mc_edge(&f,30,1,1,312500,854)==MC_HALL);
    CHECK(f.hall==5 && f.edges==6);
    puts("PASS: CW 5 4 6 2 3 1 5, 48 successor checks, 6 sequence gaps, reverse rejection");
}

int main(void)
{
    /* Independent dimensional check, Vdd in mV, shunt in milliohms.
       Exercise signed inputs including exact half-step rounding. */
    for (int n = -4095; n <= 4095; ++n) {
        int64_t top = (int64_t)abs(n) * 3300 * 1000 * 100;
        int64_t bottom = (int64_t)4096 * 50 * 100;
        int ref = (int)((top + bottom / 2) / bottom);
        CHECK(adc_nominal_centi_ma(n) == (n < 0 ? -ref : ref));
    }
    puts("PASS: 8191 signed ADC deltas, nominal mA rounded to 0.01");
    measured_cw();
    commands();
    measurements();
    limits();
    current_governor();
    persistent_current();
    handover();
    ramp();
    closed_loop(0);
    online_commands();
    closed_loop(1);
    puts("PASS: commands, Hall qualification, limits, PI handover, ramp, RUN, stop and fault latch");
    return 0;
}
