#ifndef BLDC_DRV_H
#define BLDC_DRV_H
#include <stdint.h>

#define BLDC_BASE 0x10040000u
#define BLDC_IRQ_ID 40u
#define BLDC_REG(off) (*(volatile uint32_t *)(uintptr_t)(BLDC_BASE + (off)))
enum bldc_offset {
    B_ID=0x00, B_STATUS=0x04, B_FLAGS=0x08, B_RESULT=0x0c,
    B_TIMING=0x10, B_U=0x14, B_V=0x18, B_W=0x1c, B_MODE=0x20,
    B_HALL=0x24, B_COMMIT=0x28, B_ARG=0x2c, B_CMD=0x30, B_SNAP=0x34,
    B_STOP=0x38, B_SEQ=0x3c, B_APPLIED=0x40, B_SNAP0=0x44,
    B_SNAP1=0x48, B_TICKS=0x4c, B_SPEED=0x50
};
enum bldc_opcode { B_START, B_SET_PHASE, B_CLEAR_IRQ, B_CLEAR_FAULT, B_IRQ_MASK, B_SW_FAULT };
enum bldc_irq { B_PERIOD=1u, B_HALL_UPDATE=2u, B_BREAK=4u, B_INVALID=8u };
typedef struct {
    uint32_t state, pending, ticks, speed;
} bldc_snapshot;
typedef struct {
    uint16_t psc, arr, dead_ticks, filter_ticks;
    uint32_t u, v, w;
    uint8_t align, sync_rect, hall_mask;
} bldc_config;

// Serialize these calls. Foreground must exclude the ISR while using the mailbox.
// Return zero on success, a positive motor result, or a negative local error.
int bldc_commit(const bldc_config *cfg);
int bldc_command(enum bldc_opcode op, uint32_t arg);
int bldc_snapshot_read(bldc_snapshot *s);
int bldc_stop(void);
int bldc_set_phase(const bldc_snapshot *s, uint8_t phase);
int bldc_rpm(const bldc_snapshot *s, uint32_t pole_pairs, uint32_t *rpm);
#endif
