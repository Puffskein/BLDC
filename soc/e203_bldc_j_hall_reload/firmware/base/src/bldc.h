#ifndef E203_BLDC_DIAG_H
#define E203_BLDC_DIAG_H
#include <stdint.h>
#define BLDC(offset) (*(volatile uint32_t *)(uintptr_t)(0x10040000u+(offset)))
#define PLIC_WORD(offset) (*(volatile uint32_t *)(uintptr_t)(0x0c000000u+(offset)))
enum bldc_offset {
    ID=0x00,STATUS=0x04,FLAGS=0x08,RESULT=0x0c,RATE=0x10,
    CCR_U=0x14,CCR_V=0x18,CCR_W=0x1c,MODE=0x20,HALL_CFG=0x24,
    COMMIT=0x28,ARG=0x2c,CMD=0x30,SNAP_REQ=0x34,STOP=0x38,SEQ=0x3c,
    APPLIED=0x40,SNAP0=0x44,SNAP1=0x48,TICKS=0x4c,SPEED=0x50
};
enum bldc_cmd { START,SET_PHASE,CLEAR_IRQ,CLEAR_FAULT,SET_IRQ_MASK,SW_FAULT };
enum bldc_irq { EV_PERIOD=1,EV_HALL=2,EV_BREAK=4 };
#endif
