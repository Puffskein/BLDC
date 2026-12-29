/* J-DRIVE-2.1-TUNE. Only an explicitly guarded START can drive the pads.
 * UART and CLINT are foreground tasks. PLIC 40 owns running SNAP/CMD.
 * No console output, PI, or waits for a PWM frame inside an ISR. */
#include <stdint.h>
#include <platform.h>
#include <board.h>
#include <encoding.h>
#include "bldc.h"
#include "timer_wait.h"
#include "uart_command.h"
#include "motor_control.h"
#include "adc_units.h"

extern void trap_entry(void);
enum {
    CFG_DONE = 1, CMD_DONE = 2, SNAP_DONE = 4, STOP_DONE = 8,
    LINK = 1, SNAP_OK = 32, APPLIED_OK = 64,
    HALL_OK = 3u << 19, RUNNING = 1u << 21, TRIPPED = 1u << 23,
    HW_FAULTS = 15u << 24, ERROR_IRQ = 0x7c, MOTOR_IRQ = 40
};
static struct motor m;
static volatile struct mc_feedback feedback;
static volatile enum mc_error irq_failure;
static volatile unsigned live;
/* Latest idle/start or IRQ40 snapshot. Only the foreground reads it for
 * diagnostics. Never request a second snapshot while IRQ40 owns the mailbox. */
struct hall_sample { uint32_t state, ticks, speed; };
static volatile struct hall_sample published;
static uint32_t applied, pending, issued, expected, last_control;
enum dry_state { DRY_IDLE, DRY_BUSY, DRY_DONE, DRY_FAULT, DRY_STOP };
enum { DRY_TICKS = 8 };
/* The foreground records only CCR values acknowledged by the PWM bank. */
static struct dry_result {
    enum dry_state state;
    unsigned ticks, max_ccr, hold, reduce;
} dry;
/* Shaft-end CW, index is the original CBA word. WW VV UU = 01 PWM,
 * 11 sink or 00 off. H5 V/U, H4 W/U, H6 W/V, H2 U/V, H3 U/W, H1 V/W.
 * Provisional phase assignment from hand rotation. CAL=NO is intentional. */
static const uint8_t action[8] = {0,0x34,0x0d,0x31,0x13,0x07,0x1c,0};

static inline uint32_t clock32(void) { return TIMER_READ(CLINT_MTIME); }


/* DTCM only. The foreground is the only tick writer. Stop at the first RUN
 * or shutdown, before any online retargeting. Keep STOP and IRQ paths short. */
struct start_tick {
    uint16_t ccr, next, peak, rpm;
    uint8_t level, count, hall, state;
};
enum { START_ROWS = 608 };
static struct start_tick ticks[START_ROWS];
static struct startup_log {
    unsigned mode, n, fault, initial, started, target, limits, elapsed;
    unsigned peak, peak_tick, closed, overflow, active, ramp, reached;
    volatile unsigned first, first_us, first_ccr;
} logbook;

static void finish_log(unsigned fault)
{
    if (!logbook.active) return;
    logbook.active=0;
    logbook.fault=fault;
    logbook.elapsed=(clock32()-logbook.started)*128u/5u;
    /* A trip may interrupt a partial interval before the first controller tick.
     * Read the frozen maximum only after disarming, never consume ADC_LIMIT.
     * After a handover the startup peak has already been frozen. */
    if (!logbook.closed) {
        uint32_t meta=BLDC(TRACE_PEAK);
        if ((meta & T_VALID) && (logbook.mode==1 || (meta & T_DRIVE))) {
            for (unsigned i=0;i<3;i++) {
                unsigned p=BLDC(TRACE_PEAK+4+4*i);
                int d=(int)(p&4095)-(int)((p>>12)&4095);
                unsigned a=d<0?-d:d;
                if (a>logbook.peak) {
                    logbook.peak=a;
                    logbook.peak_tick=logbook.n+1; /* last, incomplete interval */
                }
            }
        }
    }
}

static void log_tick(struct start_tick row)
{
    if (!logbook.active) return;
    if (logbook.n<START_ROWS) ticks[logbook.n++]=row;
    else logbook.overflow=1;
    if (!logbook.closed && row.peak>logbook.peak) {
        logbook.peak=row.peak;
        logbook.peak_tick=logbook.n;
    }
    if (m.state==MC_RAMP && !logbook.closed) {
        logbook.ramp=logbook.n;
        logbook.closed=1;
    }
    if (m.state==MC_RUN) {
        logbook.reached=1;
        finish_log(MC_OK);
    }
}

static int guard_profile(uint32_t g)
{
    return (g >> 20) == 0xa21u;
}

static int locked_profile(uint32_t g)
{
    return guard_profile(g) && (g & G_LOCK);
}

static int wait_flag(uint32_t bit)
{
    for (unsigned i=0; i<128; ++i) {
        if (!(BLDC(STATUS) & LINK)) return 0;
        uint32_t flags = BLDC(FLAGS);
        if (flags & (bit << 4)) return 0;
        if (flags & bit) return 1;
    }
    return 0;
}

static int command(uint32_t op, uint32_t arg)
{
    BLDC(FLAGS) = 0x22;
    BLDC(ARG) = arg;
    BLDC(CMD) = op;
    return wait_flag(CMD_DONE) && !(BLDC(RESULT) & 0xf0);
}

static int snapshot(uint32_t *state)
{
    BLDC(FLAGS) = 0x44;
    BLDC(SNAP_REQ) = 1;
    if (!wait_flag(SNAP_DONE) || !(BLDC(STATUS) & SNAP_OK)) return 0;
    *state = BLDC(SNAP0);
    return 1;
}

static void publish_hall(uint32_t state)
{
    published.state = state;
    published.ticks = BLDC(TICKS);
    published.speed = BLDC(SPEED);
}

static int sector(uint32_t s)
{
    uint32_t hall = (s >> 16) & 7u;
    return (s & HALL_OK) == HALL_OK && action[hall] &&
           command(SET_PHASE, ((s & 65535u) << 9) | (hall << 6) | action[hall]);
}

/* A live COMMIT waits for frame end in hardware. Keep IRQ 40 serviceable. */
static void submit_ccr(uint32_t value)
{
    expected = (BLDC(SEQ) + 1u) & 65535u;
    BLDC(CCR_U) = BLDC(CCR_V) = BLDC(CCR_W) = value;
    BLDC(FLAGS) = 0x11;
    issued = clock32();
    uintptr_t prev = irq_lock();
    if (!irq_failure) {
        BLDC(COMMIT) = 1;
        pending = 1;
    }
    irq_restore(prev);
}

static int finish_ccr(uint32_t value)
{
    if ((BLDC(FLAGS) & 0x11) != CFG_DONE || (BLDC(RESULT) & 15u) ||
        !(BLDC(STATUS) & APPLIED_OK) || BLDC(APPLIED) != expected ||
        BLDC(SEQ) != ((expected << 16) | expected)) return 0;
    applied = value;
    pending = 0;
    return 1;
}

static int configure_idle(uint32_t value)
{
    BLDC(RATE) = MC_RATE;
    BLDC(MODE) = MC_DEAD_TICKS;    /* Left aligned, sync rectification off. */
    BLDC(HALL_CFG) = 0x007e0004u;  /* Codes 1..6, four samples. */
    submit_ccr(value);
    return wait_flag(CFG_DONE) && finish_ccr(value);
}

static int issue_stop(void)
{
    live = 0;
    PLIC_WORD(0x2004) = 0;
    if (!(BLDC(STATUS) & LINK)) return 0;
    BLDC(FLAGS) = 0x88;
    BLDC(STOP) = 1;
    return 1;
}

static enum mc_error hall_irq(void)
{
    uint32_t s;
    if (!(BLDC(STATUS) & LINK) || !snapshot(&s)) return MC_IO;
    uint32_t events = BLDC(SNAP1);
    if ((s & (HW_FAULTS | TRIPPED)) || !(s & RUNNING) || (events & ERROR_IRQ)) return MC_HW;
    if (events & EV_HALL) {
        unsigned hall = (s >> 16) & 7u, seq = s & 65535u;
        if (!mc_forward(&feedback, seq, hall) || !sector(s)) return MC_HALL;
        /* Do the division only after the bridge has its fresh sector. */
        publish_hall(s);
        enum mc_error err = mc_edge(&feedback, seq, hall, published.speed, published.ticks, clock32());
        if (err) return err;
        if (feedback.edges==1 && logbook.active) {
            logbook.first=hall;
            logbook.first_us=(feedback.last_edge-logbook.started)*128u/5u;
            logbook.first_ccr=applied;
        }
    }
    return !events || command(CLEAR_IRQ, events) ? MC_OK : MC_IO;
}

enum { RX_SIZE = 64, TX_SIZE = 512 };
static volatile uint8_t rx[RX_SIZE];
static volatile unsigned rx_in, rx_out, lost;

void handle_m_ext_interrupt(void)
{
    uint32_t id = PLIC_WORD(0x200004);
    if (id == MOTOR_IRQ && live) {
        enum mc_error err = hall_irq();
        if (err) {
            irq_failure = err;
            issue_stop();  /* Foreground verifies the acknowledgment. */
        }
    } else if (id == PLIC_INT_UART0_BASE) {
        /* Bound RX work so continuous input cannot monopolize the CPU. */
        for (unsigned n=0; n<4 && (UART0_REG(UART_REG_IP) & UART_IP_RXWM); ++n) {
            uint32_t byte = UART0_REG(UART_REG_RXFIFO);
            if (rx_in - rx_out >= RX_SIZE) lost = 1;
            else { rx[rx_in % RX_SIZE] = (uint8_t)byte; ++rx_in; }
        }
    }
    if (id) PLIC_WORD(0x200004) = id;
}

static int shutdown_motor(enum mc_error reason)
{
    uintptr_t prev = irq_lock();
    enum mc_error interrupted = irq_failure;
    int sent = interrupted || issue_stop();
    irq_failure = MC_OK;
    irq_restore(prev);
    uint32_t s;
    int stopped = sent && wait_flag(STOP_DONE) && command(SET_IRQ_MASK, 0) &&
                  snapshot(&s) && !(s & RUNNING) && locked_profile(BLDC(GUARD_STAT));
    if (interrupted) reason = interrupted;
    if (!stopped) reason = MC_IO;
    else if (s & HW_FAULTS) reason = MC_HW;
    /* The live guard asserts the same hardware BREAK as S2. Its sticky
       source bit survives STOP, even when IRQ40 reached the fault first. */
    if (BLDC(GUARD_STAT) & G_TRIP) reason = MC_CURRENT;
    pending = 0;
    applied = 0;
    if (reason) mc_fail(&m, reason);
    else mc_stop(&m);
    finish_log(m.fault);
    if (dry.state == DRY_BUSY) dry.state = m.fault ? DRY_FAULT : DRY_STOP;
    return stopped;
}

static int hardware_init(void)
{
    uint32_t s;
    /* On cold boot only, disarm old transactions and acknowledge power-up
       trip. A real Break leaves a sticky event even if it races this clear. */
    if (BLDC(ID) != 0x424c4402u || !(BLDC(STATUS) & LINK) ||
        !locked_profile(BLDC(GUARD_STAT)) ||
        !issue_stop() || !wait_flag(STOP_DONE) || !snapshot(&s) ||
        (s & (HW_FAULTS | RUNNING)) || (BLDC(SNAP1) & ERROR_IRQ)) return 0;
    return command(CLEAR_FAULT, 1) && configure_idle(0) && snapshot(&s) &&
           !(s & (HW_FAULTS | TRIPPED | RUNNING)) && !(BLDC(SNAP1) & ERROR_IRQ);
}

static int clear_stopped(void)
{
    uint32_t s;
    if (m.state != MC_FAULT || (BLDC(GUARD_STAT) & G_TRIP) || !shutdown_motor(MC_OK) ||
        !snapshot(&s) || (s & RUNNING)) return 0;
    /* A held S2 is vetoed by Core. Only an explicit CLEAR can reach here.
       Clear old events first so a new trip is never silently consumed. */
    if (!command(CLEAR_IRQ, BLDC(SNAP1)) || !command(CLEAR_FAULT, 15) ||
        !configure_idle(0) || !snapshot(&s)) return 0;
    return mc_clear(&m, (s & HALL_OK) == HALL_OK &&
                    !(s & (HW_FAULTS | TRIPPED | RUNNING)) && !(BLDC(SNAP1) & ERROR_IRQ));
}

/* CMD=START stays reserved. The guarded mailbox owns the start token.
   Never convert an in-progress DRYRUN into a drive session. */
static enum mc_error begin_session(int drive)
{
    uint32_t s;
    /* Idle COMMIT revokes any previous phase. Select a fresh sector next. */
    if (!configure_idle(MC_INITIAL) || !snapshot(&s)) return MC_IO;
    if ((s & (HW_FAULTS | TRIPPED | RUNNING)) || (BLDC(SNAP1) & ERROR_IRQ)) return MC_HW;
    if (!sector(s)) return MC_HALL;
    publish_hall(s);
    feedback = (struct mc_feedback){.seq = s & 65535u, .hall = (s >> 16) & 7u};
    if (!command(CLEAR_IRQ, BLDC(SNAP1)) || !command(SET_IRQ_MASK, 0x7e)) return MC_IO;
    BLDC(FLAGS) = 0x22;
    logbook=(struct startup_log){.mode=drive?2u:1u,.active=1,.target=m.target,
        .initial=feedback.hall,.limits=BLDC(TUNE),.started=clock32()};
    BLDC(GUARD_CTRL) = drive ? G_DRIVE_START : G_DRY_START;
    if (!wait_flag(CMD_DONE) || (BLDC(RESULT) & 0xf0)) return MC_IO;
    /* Verify the motor-domain permit readback. Abort on loss of guard. */
    for (unsigned i = 0; ; ++i) {
        uint32_t g = BLDC(GUARD_STAT);
        if (g & G_TRIP) return MC_CURRENT;
        if (!guard_profile(g) || !(g & G_ARMED) || (g & G_FORCED)) return MC_HW;
        if (!!(g & G_LOCK) == !drive) break;
        if (!drive || i >= 63) return MC_HW;
    }
    last_control = feedback.last_edge = clock32();
    logbook.started=last_control;
    mc_begin(&m, last_control);
    if (!drive) dry.max_ccr = applied;
    live = 1;
    PLIC_WORD(0x2004) = 1u << (MOTOR_IRQ - 32);
    return MC_OK;
}

static void control(void)
{
    if (irq_failure) { shutdown_motor(irq_failure); return; }
    if (m.state == MC_FAULT) return;
    uint32_t g = BLDC(GUARD_STAT);
    if (g & G_TRIP) { shutdown_motor(MC_CURRENT); return; }
    if (!guard_profile(g) || (live && !(g & G_ARMED)) ||
        (!!(g & G_LOCK) != (!live || dry.state == DRY_BUSY))) {
        shutdown_motor(MC_HW);
        return;
    }
    if (!(BLDC(STATUS) & LINK)) { shutdown_motor(MC_IO); return; }
    if (pending) {
        if (BLDC(FLAGS) & 0x11) {
            if (!finish_ccr(m.demand)) { shutdown_motor(MC_IO); return; }
            if (dry.state == DRY_BUSY && applied > dry.max_ccr) dry.max_ccr = applied;
        } else if (clock32() - issued >= 40u) { /* about 1 ms vs 100 us frame */
            shutdown_motor(MC_IO);
            return;
        }
    }
    /* After tick eight, wait only for the last CCR acknowledgement.
       The same one-millisecond transaction timeout still applies. */
    if (live && dry.state == DRY_BUSY && !pending && dry.ticks >= DRY_TICKS) {
        if (shutdown_motor(MC_OK) && !m.fault) dry.state = DRY_DONE;
        return;
    }
    uint32_t now = clock32();
    if (now - last_control < MC_PERIOD) return;
    if (!live) {
        last_control = now;
        uint32_t s;
        if (irq_failure || !snapshot(&s) || (s & (HW_FAULTS | TRIPPED | RUNNING)))
            shutdown_motor(MC_HW);
        return;
    }
    if (pending || now - last_control >= 2u * MC_PERIOD) {
        shutdown_motor(MC_LATE);
        return;
    }
    last_control += MC_PERIOD;
    uintptr_t prev = irq_lock();
    struct mc_feedback sample = feedback;
    now = clock32();
    irq_restore(prev);
    /* Read-to-ack only here. UART requests cannot consume an interval. */
    unsigned interval = BLDC(ADC_LIMIT);
    unsigned level = (interval >> (m.state==MC_STARTUP?2:0)) & 3u;
    struct start_tick row={applied,0,interval>>16,sample.rpm,level,
        level ? m.limited_ticks+1 : 0,sample.hall,m.state};
    if (dry.state == DRY_BUSY) {
        ++dry.ticks;
        if (level == MC_CURRENT_HOLD) ++dry.hold;
        if (level == MC_CURRENT_REDUCE) ++dry.reduce;
    }
    mc_step_limited(&m, &sample, applied, now, level);
    row.next=m.demand;
    log_tick(row);
    if (m.fault || irq_failure) shutdown_motor(m.fault);
    else if (applied != m.demand) submit_ccr(m.demand);
}

/* Never spin on TXFIFO. If the host floods STATUS, drop a whole reply
   rather than delaying motor service. The protocol uses request/reply. */
static char tx[TX_SIZE];
static unsigned tx_in, tx_out;
static void text(const char *s)
{
    while (*s) { tx[tx_in % TX_SIZE] = *s++; ++tx_in; }
}
static void number(uint32_t n)
{
    char digits[11], *p = digits + sizeof digits;
    *--p = '\0';
    do { *--p = (char)('0' + n%10u); n /= 10u; } while (n);
    text(p);
}

static void signed_number(int32_t n)
{
    if (n < 0) text("-");
    number(n < 0 ? 0u - (uint32_t)n : (uint32_t)n);
}

static void report_hall(void)
{
    uint32_t s;
    /* While running, show the last accepted IRQ sample, not stale live
       hardware registers. A short critical section copies three words. */
    if (!live) {
        if (irq_failure || !(BLDC(STATUS) & LINK) || !snapshot(&s)) {
            text("ERR SNAP\r\n");
            return;
        }
        publish_hall(s);
    }
    uintptr_t prev = irq_lock();
    struct hall_sample h = published;
    unsigned cached = live, failed = irq_failure;
    irq_restore(prev);
    if (failed) { text("ERR SNAP\r\n"); return; }
    unsigned c = (h.state >> 16) & 7u;
    unsigned valid = (h.state & HALL_OK) == HALL_OK;
    unsigned measured = valid && h.speed == 1 && h.ticks;
    text("HALL=");
    for (unsigned mask=4; mask; mask >>= 1) text(c & mask ? "1" : "0");
    text(" VALID="); number(valid);
    text(" SEQ="); number(h.state & 65535u);
    text(" TICKS="); number(h.ticks);
    text(" SV="); number(measured);
    text(" TO="); number((h.speed >> 1) & 1u);
    text(" RPM="); number(measured ? (1000000000u / MC_PAIRS) / h.ticks : 0);
    text(cached ? " SRC=CACHE\r\n" : " SRC=SNAP\r\n");
}

/* Controller state belongs exclusively to the foreground. Units are Q8
 * CCR counts. Never call mc_step() or submit a COMMIT from this query. */
static void report_pi(void)
{
    unsigned on = (m.state == MC_RAMP || m.state == MC_RUN) && live;
    int32_t e = (int32_t)m.reference - (int32_t)m.rpm;
    text("PI="); number(on);
    text(" KP_Q8="); number(MC_KP);
    text(" KI_TS_Q8="); number(MC_KI_TS);
    text(" P_Q8="); signed_number(on ? MC_KP * e : 0);
    text(" I_Q8="); signed_number(m.integral);
    text(" REQ="); number(m.demand);
    text(" CCR="); number(applied);
    text(" FULL="); number(MC_FULL);
    text("\r\n");
}

static void report(void)
{
    static const char *const names[] = {"IDLE","CHECK","STARTUP","RAMP","RUN","FAULT"};
    text("STATE="); text(names[m.state]);
    text(" TARGET="); number(m.target);
    text(" REF="); number(m.reference);
    text(" RPM="); number(m.rpm);
    text(" VALID="); number(m.valid);
    text(" CCR="); number(applied);
    text(" FAULT="); number(m.fault);
    text("\r\n");
}

static void nominal_ma(int32_t delta)
{
    int32_t scaled = adc_nominal_centi_ma(delta);
    if (scaled < 0) { text("-"); scaled = -scaled; }
    uint32_t value = (uint32_t)scaled;
    number(value / 100u);
    text(".");
    if (value % 100u < 10u) text("0");
    number(value % 100u);
}

/* Hardware permission is distinct from instantaneous gate level. */
static void report_pwm(uint32_t g)
{
    text((g & G_LOCK) ? " PWM=LOCKED\r\n" : " PWM=ACTIVE\r\n");
}

/* ADC_STAT captures one coherent sample and the interval peak. */
static void adc_console(enum uart_cmd op)
{
    enum { READY=1, BUSY=2, ZERO_OK=4, BAD=8, TRIP=16, LOCKED=128, FRAME_ERR=256, SYNC=512, SERR=1024 };
    if (!(BLDC(STATUS) & LINK)) { text("ERR LINK\r\n"); return; }
    uint32_t st = BLDC(ADC_STAT);
    uint32_t g = BLDC(GUARD_STAT);
    if (!guard_profile(g)) { text("ERR PROFILE\r\n"); return; }
    int valid = (st & (READY|BUSY|ZERO_OK|BAD|TRIP|FRAME_ERR|SYNC|SERR)) == (READY|ZERO_OK|SYNC);
    if (op == UART_ADCSTAT) {
        uint32_t peak = BLDC(ADC_PEAK);
        text("READY="); number(st & READY);
        text(" ZERO="); number(!!(st & ZERO_OK));
        text(" BUSY="); number(!!(st & BUSY));
        text(" BAD="); number(!!(st & BAD));
        text(" FRAME_ERR="); number((st >> 8) & 1);
        text(" SYNC="); number(!!(st & SYNC));
        text(" SERR="); number(!!(st & SERR));
        text(" SEQ="); number(st >> 16);
        text(" PEAK="); number(peak);
        text(" PEAK_MA_NOM=");
        if (valid) nominal_ma((int32_t)peak);
        else text("NA");  /* An invalidated snapshot may retain the last peak. */
        text(" TRIP="); number(!!(st & TRIP));
        text(!(g & G_ARMED) ? " LIMIT=OFF" : (st & LOCKED) ? " LIMIT=MON" : " LIMIT=ON");
        report_pwm(g);
        return;
    }
    if (op == UART_ZERO) {
        if (!(st & LOCKED) || live || applied || pending || m.state != MC_IDLE || irq_failure ||
            (BLDC(GUARD_STAT) & (G_ARMED | G_TRIP)) ||
            (st & (READY|BUSY|TRIP|SYNC)) != (READY|SYNC)) {
            text("ERR ZERO\r\n");
        } else {
            BLDC(ADC_ZERO) = 1;
            text("OK ZERO PENDING\r\n");
        }
        return;
    }
    if (op == UART_CURRENT && !valid) {
        text("ERR UNCAL\r\n"); return;
    }
    int32_t delta[3];
    text(op == UART_CURRENT ? "DELTA" : "ADC");
    for (unsigned i = 0; i < 3; ++i) {
        uint32_t ch = BLDC(ADC_U + 4*i);
        text(i == 0 ? " U=" : i == 1 ? " V=" : " W=");
        int32_t v = ch & 4095;
        if (op == UART_CURRENT) v -= (int32_t)(ch >> 12);
        delta[i] = v;
        signed_number(v);
    }
    if (op == UART_CURRENT) {
        text(" UNIT=COUNTS MA_NOM(U,V,W)=");
        nominal_ma(delta[0]); text(",");
        nominal_ma(delta[1]); text(",");
        nominal_ma(delta[2]);
    } else { text(" READY="); number(st & READY); }
    text("\r\n");
}

/* Synthetic ADC guard -> ICB -> controller replay. The private test instance
 * and the shadow controller never submit a CCR or a command.
 * A retained result requires an explicit TESTRESET, even after STOP. */
#define TEST_IDLE 0xb1600040u
#define TEST_DONE 0xb16f247au
static struct motor shadow;
static unsigned test_result; /* 0 idle, 1 pass, 2 failed */

static int test_state_ok(void)
{
    uint32_t s;
    return !live && !pending && !applied && !irq_failure &&
           !(BLDC(GUARD_STAT) & (G_ARMED | G_TRIP)) &&
           m.state == MC_IDLE && !m.target && (BLDC(ADC_STAT) & 128u) &&
           snapshot(&s) && !(s & (RUNNING | HW_FAULTS | TRIPPED));
}

static void test_console(enum uart_cmd op)
{
    if (!(BLDC(STATUS) & LINK)) { text("ERR LINK\r\n"); return; }
    uint32_t st = BLDC(TEST_STAT);
    if (op == UART_TESTSTAT) {
        /* A link reset cannot silently turn a previous pass into a new one. */
        text(st == TEST_IDLE && !test_result ? "TEST=IDLE" :
             st == TEST_DONE && test_result == 1 ? "TEST=PASS" : "TEST=FAIL");
        text(" SRC=SYNTH TRIP="); number((st >> 3) & 1);
        report_pwm(BLDC(GUARD_STAT));
        return;
    }
    if (op == UART_TESTRESET) {
        if (!(BLDC(GUARD_STAT) & G_LOCK)) { text("ERR STATE\r\n"); return; }
        /* Deliberately separate from CLEAR. Never clear the real motor fault. */
        BLDC(TEST_CTRL) = 0;
        for (unsigned i=0; i<128; ++i) {
            if (BLDC(TEST_STAT) != TEST_IDLE) continue;
            if (shadow.fault) mc_clear(&shadow, 1);
            mc_stop(&shadow);
            test_result = 0;
            text("OK TESTRESET\r\n");
            return;
        }
        test_result = 2;
        text("ERR TESTRESET\r\n");
        return;
    }
    if (!test_state_ok()) { text("ERR STATE\r\n"); return; }
    if (test_result || st != TEST_IDLE) { text("ERR TESTRESET\r\n"); return; }

    test_result = 2;
    BLDC(TEST_CTRL) = 1;
    for (unsigned i=0; i<512; ++i) {
        st = BLDC(TEST_STAT);
        if (st & 6u) break;
    }
    /* The exact word checks the device tag, lock, six measured decisions,
       valid zero, ready, no error, completion, and the final latched trip. */
    if (st != TEST_DONE) { text("ERR SELFTEST HW\r\n"); return; }

    static const uint8_t expected[6] = {130,130,100,110,0,0};
    const struct mc_feedback sample = {0};
    uint32_t trace[6];
    int ok = mc_target(&shadow,800) && mc_request(&shadow);
    mc_begin(&shadow,0);
    ok = ok && shadow.demand == MC_INITIAL && shadow.state == MC_STARTUP;
    for (unsigned i=0; i<6; ++i) {
        unsigned action = (st >> (8+2*i)) & 3u;
        mc_step_limited(&shadow,&sample,shadow.demand,(i+1)*MC_PERIOD,action);
        trace[i] = shadow.demand;
        if (trace[i] != expected[i] || shadow.state != (i<4 ? MC_STARTUP : MC_FAULT) ||
            shadow.fault != (i<4 ? MC_OK : MC_CURRENT)) ok = 0;
        if (i == 4) mc_stop(&shadow); /* STOP cannot clear a trip */
    }
    if (!ok) { text("ERR SELFTEST CTRL\r\n"); return; }
    if (!test_state_ok() || BLDC(TEST_STAT) != TEST_DONE) {
        text("ERR SELFTEST STATE\r\n"); return;
    }
    test_result = 1;
    text("TEST=PASS SRC=SYNTH SIM_CCR="); number(MC_INITIAL);
    for (unsigned i=0; i<6; ++i) { text(","); number(trace[i]); }
    text(" TRIP=1 PWM=LOCKED\r\n");
}

static void guard_console(enum uart_cmd op)
{
    uint32_t g = BLDC(GUARD_STAT);
    if (!guard_profile(g)) { text("ERR PROFILE\r\n"); return; }
    if (op == UART_GUARDSTAT) {
        text("ARM="); number(g & G_ARMED);
        text(" OK="); number(!!(g & G_OK));
        text(" TRIP="); number(!!(g & G_TRIP));
        text(" LEVEL="); number((g >> 3) & 3u);
        text(" INJECT="); number(!!(g & G_FORCED));
        text(" PEAK="); number((g >> 8) & 4095u);
        report_pwm(g);
        return;
    }
    if (op == UART_DRYSTAT) {
        static const char *const states[] = {"IDLE","BUSY","DONE","FAULT","STOP"};
        text("DRY="); text(states[dry.state]);
        text(" TICKS="); number(dry.ticks);
        text(" MAX_CCR="); number(dry.max_ccr);
        text(" HOLD="); number(dry.hold);
        text(" REDUCE="); number(dry.reduce);
        report_pwm(g);
        return;
    }
    if (op == UART_TRIPTEST) {
        /* Error injection enters the live hardware guard. Acknowledge only
           a new, retained trip and a completed STOP, never a prior fault. */
        if ((g & (G_ARMED | G_TRIP | G_FORCED)) == G_ARMED && !m.fault && !irq_failure) {
            BLDC(GUARD_CTRL) = G_INJECT;
            g = BLDC(GUARD_STAT);
            if ((g & (G_TRIP | G_FORCED)) == (G_TRIP | G_FORCED) &&
                shutdown_motor(MC_CURRENT)) {
                text("OK TRIPTEST\r\n");
                return;
            }
        }
        text("ERR TRIPTEST\r\n");
        return;
    }
    uint32_t s;
    int ready = (g & G_LOCK) && !live && !pending && !applied && !irq_failure && m.state == MC_IDLE &&
                (g & (G_TRIP | G_OK)) == G_OK && (BLDC(STATUS) & LINK) &&
                snapshot(&s) && !(s & (HW_FAULTS | TRIPPED | RUNNING)) &&
                !(BLDC(SNAP1) & ERROR_IRQ);
    if (op == UART_GUARD) {
        if (ready && !(g & G_ARMED)) {
            BLDC(GUARD_CTRL) = G_ARM;
            if ((BLDC(GUARD_STAT) & (G_ARMED | G_TRIP)) == G_ARMED) {
                text("OK GUARD\r\n");
                return;
            }
        }
        text("ERR GUARD\r\n");
        return;
    }
    const int drive = op == UART_START;
    const char *rejected = drive ? "ERR START\r\n" : "ERR DRYRUN\r\n";
    if ((!drive && op != UART_DRYRUN) || !ready || !(g & G_ARMED) ||
        (g & G_FORCED) || !m.target || (drive && test_result == 2)) {
        text(rejected);
        return;
    }
    if ((s & HALL_OK) != HALL_OK || !action[(s >> 16) & 7u]) { text("ERR HALL\r\n"); return; }
    if (!mc_request(&m)) { text(rejected); return; }
    if (!drive) dry = (struct dry_result){.state = DRY_BUSY};
    enum mc_error err = begin_session(drive);
    if (err) {
        shutdown_motor(err);
        text(err == MC_HALL ? "ERR HALL\r\n" : rejected);
    } else text(drive ? "OK START\r\n" : "OK DRYRUN\r\n");
}

/* HISTORY is a stopped-state stream. Pack only one complete line at a
 * time, returning to control and RX while the UART drains. The only MMIO
 * write selects a physical record in a frozen diagnostic bank. */
static unsigned history_bank, history_row;

static void hex_digits(uint32_t value, unsigned digits)
{
    while (digits)
        tx[tx_in++ % TX_SIZE] = "0123456789ABCDEF"[(value >> (4 * --digits)) & 15];
}

static void history_words(unsigned base)
{
    for (unsigned i = 0; i < 4; ++i) {
        if (i) text(",");
        hex_digits(BLDC(base + i * 4), 8);
    }
    text("\r\n");
}

static void history_next(void)
{
    unsigned bank = history_bank - 1;
    uint32_t head = BLDC(HIST_A + 4 * bank);
    unsigned count = (head >> 24) & 63;
    if (history_row < count) {
        unsigned index = bank * 32 + (((head >> 19) - count + history_row++) & 31);
        BLDC(HIST_SELECT) = index;
        text("H");
        hex_digits(index, 2);
        text("=");
        history_words(HIST_DATA);
    } else {
        history_row = 0;
        if (++history_bank > 2) {
            history_bank = 0;
            text("END HISTORY\r\n");
        }
    }
}

/* Frozen ADC events. Never revisit ADC_LIMIT, the live ADC snapshot, or
 * post-STOP values of applied. The PEAK bank changes while monitoring,
 * so read all banks only with the output locked and monitoring disarmed. */
static void report_trace(enum uart_cmd op)
{
    static const char *const causes[] = {
        "OVER","FRAME","RAIL","STALE","SYNC","LINK","INJECT","CPU","OTHER"
    };
    uint32_t g = BLDC(GUARD_STAT);
    if (!guard_profile(g)) { text("ERR PROFILE\r\n"); return; }
    if (live || (m.state != MC_IDLE && m.state != MC_FAULT) ||
        (g & (G_ARMED | G_LOCK)) != G_LOCK) {
        text("ERR STATE\r\n");
        return;
    }
    if (op == UART_HISTORY) {
        if ((BLDC(HIST_A) | BLDC(HIST_B)) >> 31) { text("ERR STATE\r\n"); return; }
        text("HISTORY=");
        history_words(HIST_A);
        history_bank = 1;
        history_row = 0;
        return;
    }
    unsigned base = op == UART_TRACE ? TRACE_TRIP :
                    op == UART_TRACEBAD ? TRACE_BAD : TRACE_PEAK;
    uint32_t meta = BLDC(base);
    text(op == UART_TRACE ? "TRACE=" : op == UART_TRACEBAD ? "TRACEBAD=" : "TRACEPEAK=");
    if (!(meta & T_VALID)) { text("NONE\r\n"); return; }
    text(op == UART_TRACE ? "TRIP" : op == UART_TRACEBAD ? "BAD" : "MAX");
    text(" SEQ="); number(meta >> 16);
    unsigned mask = meta & T_MASK;
    const char *cause = mask ? "MULTI" : "VALID";
    for (unsigned i=0; i<9; ++i)
        if (mask == (1u << i)) cause = causes[i];
    text(" CAUSE="); text(cause);
    text(" MASK="); number(mask);
    text(" FRAME="); number(!!(meta & T_FRAME));
    text(" DRIVE="); number(!!(meta & T_DRIVE));
    text(" SYNC="); number(!!(meta & T_DRIVE_SYNC));
    text(" CCR=");
    uint32_t ccr = BLDC(base+16);
    if (meta & T_CCR_VALID) number(ccr & 0x1ffffu);
    else text("NA");
    text(" PEND="); number(!!(meta & T_CFG_BUSY));

    int32_t raw[3], offset[3];
    for (unsigned i=0; i<3; ++i) {
        uint32_t data = BLDC(base+4+4*i);
        raw[i] = data & 4095;
        offset[i] = (data >> 12) & 4095;
    }
    /* A rejected conversion can be useful as raw evidence only. */
    for (unsigned field=0; field<3; ++field) {
        text(field == 0 ? " RAW=" : field == 1 ? " ZERO=" : " DELTA=");
        if ((field != 1 && !(meta & T_FRAME)) || (field != 0 && !(meta & T_ZERO)) ||
            (field == 2 && mask > 1)) {
            text("NA");
            continue;
        }
        for (unsigned i=0; i<3; ++i) {
            if (i) text(",");
            signed_number(field == 0 ? raw[i] : field == 1 ? offset[i] : raw[i]-offset[i]);
        }
    }
    /* BAD only: bit 17 distinguishes a later invalidation from the
       triggering trip, even when both have the same frame counter. */
    if (op == UART_TRACEBAD) text((ccr & (1u<<17)) ? " POST=1" : " POST=0");
    text("\r\n");
}


static unsigned stream, cursor;
static void field(const char *tag, unsigned value) { text(tag); number(value); }
static void pair_out(unsigned tune) {
    field("L1=",tune&255); field(" L2=",tune>>16); text(" L3=600");
}
static void tune_console(enum uart_cmd op, uint32_t arg)
{
    uint32_t g=BLDC(GUARD_STAT);
    if (!guard_profile(g)) { text("ERR PROFILE\r\n"); return; }
    unsigned pair=BLDC(TUNE);
    if (op==UART_LIMITSTAT) {
        pair_out(pair); text(" RUN=160,240,600\r\n");
        return;
    }
    if (!locked_profile(g) || (g & (G_ARMED|G_TRIP|G_FORCED)) ||
        live || pending || applied || irq_failure || m.state!=MC_IDLE ||
        (BLDC(ADC_STAT)&2) || (BLDC(TEST_STAT)&1) || !(BLDC(STATUS)&LINK)) {
        text("ERR STATE\r\n"); return;
    }
    unsigned l1=op==UART_LIMIT1?arg:pair&255;
    unsigned l2=op==UART_LIMIT2?arg:pair>>16;
    if (op==UART_LIMITRESET) { l1=160; l2=240; }
    if (!l1 || l1>239 || l1>=l2 || l2>399) { text("ERR RANGE\r\n"); return; }
    pair=l1|(l2<<16);
    BLDC(TUNE)=pair;
    if (BLDC(TUNE)!=pair) { text("ERR STATE\r\n"); return; }
    text(op==UART_LIMITRESET?"OK LIMITRESET\r\n":op==UART_LIMIT1?"OK LIMIT1\r\n":"OK LIMIT2\r\n");
}
static void log_console(enum uart_cmd op)
{
    unsigned g=BLDC(GUARD_STAT);
    if (!locked_profile(g) || (g&G_ARMED) || live || logbook.active ||
        (m.state!=MC_IDLE && m.state!=MC_FAULT)) { text("ERR STATE\r\n"); return; }
    if (!logbook.mode) { text("ERR EMPTY\r\n"); return; }
    if (op==UART_STARTSTAT) {
        text(logbook.mode==1?"MODE=DRY":"MODE=REAL");
        field(" N=",logbook.n); field(" FAULT=",logbook.fault);
        field(" H0=",logbook.initial); field(" H1=",logbook.first);
        field(" FIRST_US=",logbook.first_us); field(" FIRST_CCR=",logbook.first_ccr);
        field(" US=",logbook.elapsed); field(" TARGET=",logbook.target);
        field(" RAMP_T=",logbook.ramp); field(" RUN=",logbook.reached);
        field(" FULL=",logbook.overflow); text(" "); pair_out(logbook.limits);
    } else if (op==UART_STARTPEAK) {
        field("PEAK=",logbook.peak); field(" T=",logbook.peak_tick);
        text(" UNIT=COUNTS");
    } else {
        cursor=0; stream=op;
        field(op==UART_LIMITLOG?"LIMITLOG N=":"STARTLOG N=",logbook.n);
    }
    text("\r\n");
}
static void log_next(void)
{
    if (cursor>=logbook.n) {
        text(stream==UART_LIMITLOG?"END LIMITLOG\r\n":"END STARTLOG\r\n");
        stream=0;
        return;
    }
    const struct start_tick *p=&ticks[cursor++];
    if (stream==UART_LIMITLOG && !p->level) return;
    field("T=",cursor); field(" CCR=",p->ccr); field(" NEXT=",p->next);
    field(" PK=",p->peak); field(" LV=",p->level); field(" CNT=",p->count);
    field(" H=",p->hall); field(" RPM=",p->rpm); field(" S=",p->state);
    text("\r\n");
}

static void console(void)
{
    static struct uart_line line;
    if (tx_in != tx_out && !(UART0_REG(UART_REG_TXFIFO) & 0x80000000u)) {
        UART0_REG(UART_REG_TXFIFO) = (uint8_t)tx[tx_out % TX_SIZE];
        ++tx_out;
    }
    if (history_bank && tx_in - tx_out <= TX_SIZE - 41) history_next();
    if (stream && tx_in - tx_out <= TX_SIZE - 96) log_next();
    if (rx_in == rx_out && !lost) return;
    uintptr_t prev = irq_lock();
    int byte;
    if (lost) {
        lost = 0; rx_out = rx_in; byte = -1;
    } else {
        byte = rx[rx_out % RX_SIZE]; ++rx_out;
    }
    irq_restore(prev);
    if (byte < 0) shutdown_motor(MC_RX);

    uint32_t rpm = 0;
    enum uart_cmd op = uart_feed(&line, byte, &rpm);
    if (op == UART_NONE) return;
    int stop = op == UART_STOP || (op == UART_RPM && !rpm);
    /* Reserve a whole HELP reply, including CRLF. */
    int room = tx_in - tx_out <= TX_SIZE - 256;
    if (stop) {
        stream = 0;
        history_bank = 0;  /* Abort without footer. STOP remains unconditional. */
        int ok = shutdown_motor(MC_OK);
        if (room) text(ok ? "OK STOP\r\n" : "ERR STOP\r\n");
    } else if (!room || history_bank || stream) {
        return;
    } else if (op>=UART_LIMITSTAT && op<=UART_LIMITRESET) {
        tune_console(op,rpm);
    } else if (op>=UART_STARTSTAT && op<=UART_LIMITLOG) {
        log_console(op);
    } else if (op == UART_RPM) {
        if (m.state != MC_IDLE && m.state != MC_RUN) text("ERR STATE\r\n");
        else if (!mc_target(&m, rpm)) text("ERR RANGE\r\n");
        else { text("OK RPM "); number(m.target); text("\r\n"); }
    } else if (op == UART_ADC || op == UART_ADCSTAT || op == UART_CURRENT || op == UART_ZERO) {
        adc_console(op);
    } else if (op == UART_SELFTEST || op == UART_TESTSTAT || op == UART_TESTRESET) {
        test_console(op);
    } else if (op == UART_GUARD || op == UART_GUARDSTAT || op == UART_TRIPTEST ||
               op == UART_START || op == UART_DRYRUN || op == UART_DRYSTAT) {
        guard_console(op);
    } else if (op == UART_TRACE || op == UART_TRACEBAD || op == UART_TRACEPEAK || op == UART_HISTORY) {
        report_trace(op);
    } else if (op == UART_CLEAR) {
        text(clear_stopped() ? "OK CLEAR\r\n" : "ERR CLEAR\r\n");
    } else if (op == UART_STATUS) report();
    else if (op == UART_HALL) report_hall();
    else if (op == UART_PI) report_pi();
    else if (op == UART_VERSION) {
        text("FW=J-DRIVE-2.1-TUNE BOARD=19 PWM=GUARDED PP=");
        number(MC_PAIRS);
        text(" CAL=NO DT="); number(MC_DEAD_TICKS); text(" LIM=160,240,600\r\n");
    }
    else if (op == UART_HELP) text("VERSION ADC ADCSTAT ZERO CURRENT HALL PI STATUS HELP RPM STOP CLEAR SELFTEST TESTSTAT TESTRESET GUARD GUARDSTAT DRYRUN DRYSTAT TRIPTEST TRACE TRACEBAD TRACEPEAK START HISTORY LIMITSTAT LIMIT1 LIMIT2 LIMITRESET STARTSTAT STARTPEAK STARTLOG LIMITLOG\r\n");
    else if (op == UART_BAD_RANGE) text("ERR RANGE\r\n");
    else if (op == UART_TOO_LONG) text("ERR LONG\r\n");
    else if (op == UART_RX_LOST) text("ERR RX\r\n");
    else text("ERR CMD\r\n");
}

int main(void)
{
    clear_csr(mstatus, MSTATUS_MIE);
    write_csr(mie, 0);
    write_csr(mtvec, (uintptr_t)&trap_entry);
    timer_stop();
    GPIO_REG(GPIO_INPUT_EN) = IOF0_UART0_MASK;
    GPIO_REG(GPIO_IOF_SEL) = 0;
    GPIO_REG(GPIO_IOF_EN) = IOF0_UART0_MASK;
    UART0_REG(UART_REG_DIV) = BOARD_UART_DIV;
    UART0_REG(UART_REG_TXCTRL) = UART_TXEN;
    UART0_REG(UART_REG_RXCTRL) = UART_RXEN;
    PLIC_WORD(4u * MOTOR_IRQ) = 2;
    PLIC_WORD(4u * PLIC_INT_UART0_BASE) = 1;
    PLIC_WORD(0x200000) = 0;
    PLIC_WORD(0x2000) = 1u << PLIC_INT_UART0_BASE;
    UART0_REG(UART_REG_IE) = UART_IP_RXWM;
    if (!hardware_init()) mc_fail(&m, MC_HW);
    last_control = clock32();
    text(m.fault ? "FAULT\r\n" : "READY\r\n");
    set_csr(mie, MIE_MEIE);
    set_csr(mstatus, MSTATUS_MIE);
    for (;;) {
        control();
        console();
    }
}
