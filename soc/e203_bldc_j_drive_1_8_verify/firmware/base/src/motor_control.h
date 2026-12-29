#ifndef SOFTSTART_MOTOR_CONTROL_H
#define SOFTSTART_MOTOR_CONTROL_H

#include <stdint.h>

/* J-DRIVE bench settings. Check motor, switches and isolation before power.
 * CLINT = 20 MHz / 512. Counters use unsigned subtraction across rollover. */
enum {
    MC_RATE = 3750, MC_FULL = 2 * MC_RATE, MC_PAIRS = 4,
    MC_MIN_RPM = 100, MC_MAX_TARGET = 2000, MC_MAX_MEASURED = 3000,
    MC_DEAD_TICKS = 100, /* 1 us at motor100, no sync rectification */
    MC_INITIAL = 120, MC_START_STEP = 10, MC_START_LIMIT = 375,
    MC_LIMIT = 1500, MC_SLEW = 30,
    /* Supervisory timeout for simulation. It cannot replace fast TRIP. */
    MC_LIMIT_TICKS = 10, /* consecutive HOLD/REDUCE intervals, ~100 ms */
    MC_PERIOD = 391, MC_NO_EDGE = 9766, MC_START_TIMEOUT = 39063,
    MC_RAMP_STEPS = 300, MC_SETTLE_STEPS = 200,
    MC_UP_STEP = 2, MC_DOWN_STEP = 1, /* rpm per control tick, RUN retargets only */
    MC_Q = 256, MC_KP = 384, MC_KI_TS = 4
};

/* A 10 kHz frame lasts 10000 ticks. Keep at least part of the initial
 * high pulse after the turn-on delay. CCR is a request, not gate duty. */
#if __STDC_VERSION__ >= 201112L
_Static_assert(MC_INITIAL * 10000 > MC_DEAD_TICKS * MC_FULL, "startup pulse too short");
_Static_assert(MC_INITIAL <= MC_START_LIMIT && MC_START_LIMIT <= MC_LIMIT &&
               MC_LIMIT < MC_FULL && MC_DEAD_TICKS <= 4095, "bad drive limits");
#endif

enum mc_state { MC_IDLE, MC_CHECK, MC_STARTUP, MC_RAMP, MC_RUN, MC_FAULT };
enum mc_error {
    MC_OK, MC_HW, MC_HALL, MC_SPEED, MC_OVERSPEED, MC_STALL,
    MC_START_LIMITED, MC_START_TIMEOUT_ERR, MC_TRACKING, MC_IO, MC_LATE, MC_RX,
    MC_CURRENT
};

/* Worst current action observed since the preceding control tick.
 * Invalid, stale and uncalibrated feedback must be passed as TRIP. */
enum mc_current_action {
    MC_CURRENT_OK, MC_CURRENT_HOLD, MC_CURRENT_REDUCE, MC_CURRENT_TRIP
};

/* Single writer while running: IRQ 40. Foreground takes a short locked copy. */
struct mc_feedback {
    uint32_t hall, seq, edges, last_edge, rpm, consecutive;
};
struct motor {
    enum mc_state state;
    enum mc_error fault;
    uint32_t target, reference, rpm, valid, demand, start_time;
    uint32_t base, step, stable, last_seen;
    int32_t integral;
    uint32_t online_steps; /* 0 selects the original startup interpolation. */
    uint32_t limited_ticks; /* survives PI handover and RUN retargeting */
};

int mc_target(struct motor *m, uint32_t rpm);
int mc_request(struct motor *m);
void mc_begin(struct motor *m, uint32_t now);
void mc_stop(struct motor *m);
void mc_fail(struct motor *m, enum mc_error why);
int mc_clear(struct motor *m, int hardware_ok);
int mc_forward(const volatile struct mc_feedback *f, uint32_t seq, uint32_t hall);
enum mc_error mc_edge(volatile struct mc_feedback *f, uint32_t seq, uint32_t hall,
                      uint32_t speed, uint32_t ticks, uint32_t now);
void mc_step_limited(struct motor *m, const struct mc_feedback *f, uint32_t applied,
                     uint32_t now, unsigned limit);
/* Compatibility entry point for the existing synthetic plant. */
void mc_step(struct motor *m, const struct mc_feedback *f, uint32_t applied, uint32_t now);
#endif
