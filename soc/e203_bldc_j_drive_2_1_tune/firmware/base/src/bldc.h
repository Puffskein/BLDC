#ifndef E203_BLDC_DIAG_H
#define E203_BLDC_DIAG_H
#include <stdint.h>
#define BLDC(offset) (*(volatile uint32_t *)(uintptr_t)(0x10040000u+(offset)))
#define PLIC_WORD(offset) (*(volatile uint32_t *)(uintptr_t)(0x0c000000u+(offset)))
enum bldc_offset {
    ID=0x00,STATUS=0x04,FLAGS=0x08,RESULT=0x0c,RATE=0x10,
    CCR_U=0x14,CCR_V=0x18,CCR_W=0x1c,MODE=0x20,HALL_CFG=0x24,
    COMMIT=0x28,ARG=0x2c,CMD=0x30,SNAP_REQ=0x34,STOP=0x38,SEQ=0x3c,
    APPLIED=0x40,SNAP0=0x44,SNAP1=0x48,TICKS=0x4c,SPEED=0x50,
    ADC_STAT=0x54,ADC_U=0x58,ADC_V=0x5c,ADC_W=0x60,ADC_ZERO=0x64,
    ADC_LIMIT=0x68,ADC_PEAK=0x6c,TEST_CTRL=0x70,TEST_STAT=0x74,
    GUARD_CTRL=0x78,GUARD_STAT=0x7c,
    TRACE_TRIP=0x80,TRACE_BAD=0x94,TRACE_PEAK=0xa8,
    HIST_A=0xc0,HIST_B=0xc4,HIST_ZERO0=0xc8,HIST_ZERO1=0xcc,
    HIST_SELECT=0xd0,HIST_DATA=0xd4, TUNE=0xe4
};
/* Frozen trace banks. All five words are side-effect-free, even on link loss. */
enum trace_meta {
    T_MASK=0x1ff, T_DRIVE_SYNC=1u<<9, T_CCR_VALID=1u<<10, T_CFG_BUSY=1u<<11,
    T_DRIVE=1u<<12, T_ZERO=1u<<13, T_FRAME=1u<<14, T_VALID=1u<<15
};
enum guard_cmd { G_ARM=1, G_DRY_START=2, G_INJECT=3, G_DRIVE_START=4 };
enum guard_status { G_ARMED=1, G_OK=2, G_TRIP=4, G_LOCK=32, G_FORCED=64 };
enum bldc_cmd { START,SET_PHASE,CLEAR_IRQ,CLEAR_FAULT,SET_IRQ_MASK,SW_FAULT };
enum bldc_irq { EV_PERIOD=1,EV_HALL=2,EV_BREAK=4 };
#endif
