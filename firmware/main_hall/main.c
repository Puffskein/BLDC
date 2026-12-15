#include "bldc_drv.h"

// Hart 0, aligned 32-bit accesses. Only the dedicated test owns this PLIC.
// The outputs are disabled. No START command, pin mapping or commutation table.
#define PLIC(off) (*(volatile uint32_t *)(uintptr_t)(0x0c000000u + (off)))
#define ENABLE40 (1u << (BLDC_IRQ_ID-32u))
#define CLAIM 0x200004u
#define ENABLE 0x2004u
#define SOURCES (B_HALL_UPDATE | B_BREAK | B_INVALID | B_PERIOD)
static volatile bldc_snapshot last;
static volatile uint32_t counts[4], handled, error_code;
// Leave zero until the actual motor and the six Hall transitions are verified.
static volatile uint32_t verified_pole_pairs, last_rpm, rpm_valid;

void handle_m_ext_interrupt(void)
{
    uint32_t id=PLIC(CLAIM);//询问是否为BLDC发出中断
    if (!id) return;
    if (id!=BLDC_IRQ_ID) {
        error_code=0x41;
    } else {
        bldc_snapshot s;
        if (bldc_snapshot_read(&s)) error_code=0x42;//读取快照判断中断事件
        else {
            uint32_t causes = s.pending & SOURCES;
            last.state=s.state;
            last.pending=s.pending;
            last.ticks=s.ticks;
            last.speed=s.speed;
            uint32_t measured=0;
            rpm_valid=(bldc_rpm(&s,verified_pole_pairs,&measured)==0);
            last_rpm=measured;
            for (unsigned i=0; i<4; ++i)
                if (causes & (1u<<i)) ++counts[i];
            // Only acknowledge events that have been observed. No fault reset.
            if (causes && bldc_command(B_CLEAR_IRQ,causes)) error_code=0x43;//清除外设中断
            if (causes & B_HALL_UPDATE) ++handled;
            // A newer Hall sample can hold IRQ high. Permit a subsequent
            // claim, do not wait forever for all sources to be inactive.
            if (!(BLDC_REG(B_STATUS)&1u)) error_code=0x44;
        }
    }
    if (error_code) {
        PLIC(ENABLE)=0;
        __asm__ volatile("csrw mie, zero" ::: "memory");
    }
    PLIC(CLAIM)=id;
}

static void fail(unsigned code)
{
    __asm__ volatile("csrci mstatus, 8" ::: "memory");
    BLDC_REG(B_ARG)=0xdead0000u | code;
    for (;;) __asm__ volatile("nop");
}

int main(void)
{
    // Synthetic three-Hall fixture only. These values are not motor calibration.
    static const bldc_config cfg={.arr=9999,.filter_ticks=4,.hall_mask=0x7e};
    // Exercise RPM arithmetic on a synthetic interval, never as calibration.
    static const bldc_snapshot fixture={.ticks=500000,.speed=1};
    uint32_t example;
    if (bldc_rpm(&fixture,2,&example) || example!=1000u ||
        bldc_rpm(&fixture,0,&example)==0) fail(7);
    bldc_snapshot initial;
    if (BLDC_REG(B_ID)!=0x424c4401u) fail(1);
    if (bldc_commit(&cfg)) fail(2);
    if (bldc_snapshot_read(&initial) || !(initial.state & (1u<<20))) fail(3);
    if (bldc_command(B_CLEAR_IRQ,initial.pending)) fail(4);
    PLIC(0x2000)=0;
    PLIC(ENABLE)=0;
    PLIC(BLDC_IRQ_ID*4u)=1;
    PLIC(0x200000)=0;
    PLIC(ENABLE)=ENABLE40;//BLDC中断初始化
    if (PLIC(ENABLE)!=ENABLE40) fail(5);
    if (bldc_command(B_IRQ_MASK,SOURCES)) fail(6);
    __asm__ volatile("csrs mie, %0" :: "r"(1u<<11) : "memory");
    __asm__ volatile("csrsi mstatus, 8" ::: "memory");

    // The testbench observes writes to the argument shadow only. They never
    // issue a motor command. Interrupts own the mailbox between markers.
    for (unsigned stage=1; stage<=4; ++stage) {
        __asm__ volatile("csrci mstatus, 8" ::: "memory");
        BLDC_REG(B_ARG)=0x48414c30u+stage;
        __asm__ volatile("csrsi mstatus, 8" ::: "memory");
        if (stage<4) {
            while (handled<stage && !error_code) __asm__ volatile("" ::: "memory");
            if (error_code) fail(error_code);
        }
    }
    for (;;) __asm__ volatile("nop");
}
