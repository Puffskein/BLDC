/* Internal diagnostic wiring only. No phase requests reach board pins. */
#include <stdint.h>
#include <platform.h>
#include <board.h>
#include <encoding.h>
#include "bldc.h"
#include "timer_wait.h"

extern void trap_entry(void);
static volatile uint32_t events_done, next_cause, expected_hall, last_seq, speed_samples;
static volatile uint32_t error;
static void puts_uart(const char *s)
{
    while (*s) {
        while (UART0_REG(UART_REG_TXFIFO) & 0x80000000u) {}
        UART0_REG(UART_REG_TXFIFO) = (uint8_t)*s++;
    }
}

static void stop_with_error(uint32_t code) __attribute__((noreturn));
static void stop_with_error(uint32_t code)
{
    clear_csr(mstatus, MSTATUS_MIE);
    write_csr(mie, 0);
    error = code;
    GPIO_REG(GPIO_OUTPUT_VAL) = 8u;  /* Assert internal Break even if CDC stalled. */
    BLDC(STOP) = 1;
    const char hex[] = "0123456789ABCDEF";
    char msg[] = "FAIL 00\r\n";
    msg[5] = hex[(code>>4)&15]; msg[6] = hex[code&15];
    puts_uart(msg);
    for (;;) CPU_WAIT();
}

static inline void check(int ok, uint32_t code)
{
    if (!ok) stop_with_error(code);
}

/* Each mailbox has one owner. No main-loop transactions during a live ISR. */
static void submit(uint32_t offset, uint32_t word, uint32_t flag)
{
    BLDC(FLAGS) = flag | (flag << 4);
    BLDC(offset) = word;
    for (unsigned n=0; n<4096; ++n) {
        uint32_t f = BLDC(FLAGS);
        if (f & (flag<<4)) stop_with_error(0x10+flag);
        if (f & flag) {
            if (flag == 2) check((BLDC(RESULT)&0xf0u)==0,0x20+word);
            if (flag == 1) check((BLDC(RESULT)&15u)==0,0x2f);
            return;
        }
    }
    stop_with_error(0x30+flag);
}
static inline void cmd(uint32_t opcode, uint32_t argument)
{
    BLDC(ARG) = argument;
    submit(CMD,opcode,2);
}
static inline uint32_t snapshot(void)
{
    submit(SNAP_REQ,1,4);
    check(BLDC(STATUS)&0x20u,0x40);
    return BLDC(SNAP0);
}

/* Synthetic forward sequence 001,011,010,110,100,101. Bench fixture only.
   Each action is {W,V,U}. 01 PWM, 11 low-side return, 00 off. */
static void select_sector(uint32_t s)
{
    static const uint8_t act[8] = {0,0x0d,0x34,0x31,0x13,0x1c,0x07,0};
    unsigned hall=(s>>16)&7u;
    check((s & 0x00980000u)==0x00180000u && hall==expected_hall && act[hall],0x41);
    unsigned seq=s&65535u;
    check(seq==((last_seq+1u)&65535u),0x42);
    cmd(SET_PHASE,(seq<<9)|(hall<<6)|act[hall]);
    last_seq=seq;
}

void handle_m_ext_interrupt(void)
{
    uint32_t id = PLIC_WORD(0x200004);
    check(id==40,0x50);
    uint32_t s = snapshot(), cause=next_cause;
    uint32_t pending=BLDC(SNAP1);
    check((pending&cause)!=0 && !(pending&0x78u),0x51);
    if (cause==EV_PERIOD) {
        check((s & 0x00e00000u)==0x00600000u,0x52);
        cmd(SET_IRQ_MASK,EV_HALL|EV_BREAK);
    } else if (cause==EV_HALL) {
        select_sector(s);
        if (last_seq>=3) {
            check(BLDC(SPEED)==1 && BLDC(TICKS)!=0,0x53);
            ++speed_samples;
        }
    } else {
        check(cause==EV_BREAK && (s&0x01e00000u)==0x01800000u,0x54);
    }
    cmd(CLEAR_IRQ,pending);
    unsigned n=0;
    while ((BLDC(STATUS)&0x80u)!=0) check(++n<256,0x55);
    PLIC_WORD(0x200004)=id;
    ++events_done;
}
static void await_event(unsigned n)
{
    for (unsigned i=0;i<12000;++i) {
        if (events_done==n) return;
    }
    stop_with_error(0x60+n);
}

int main(void)
{
    clear_csr(mstatus, MSTATUS_MIE);
    write_csr(mie,0);
    write_csr(mtvec,(uintptr_t)&trap_entry);
    timer_stop();
    GPIO_REG(GPIO_OUTPUT_VAL)=1;
    GPIO_REG(GPIO_OUTPUT_EN)=15u;
    GPIO_REG(GPIO_INPUT_EN)=IOF0_UART0_MASK | 0x3f00u;
    GPIO_REG(GPIO_IOF_SEL)=0;
    GPIO_REG(GPIO_IOF_EN)=IOF0_UART0_MASK;
    UART0_REG(UART_REG_DIV)=SYSTEM_CLK_FREQ/115200u-1u;
    UART0_REG(UART_REG_TXCTRL)=UART_TXEN;
    UART0_REG(UART_REG_RXCTRL)=UART_RXEN;
    UART0_REG(UART_REG_IE)=0;
    check(BLDC(ID)==0x424c4402u,1);
    check((BLDC(STATUS)&0x1fu)==1,2);
    /* The E203 PLIC instance expects aligned 32-bit enables. */
    PLIC_WORD(0x0a0)=1;
    PLIC_WORD(0x200000)=0;
    PLIC_WORD(0x2004)=1u<<8;
    check((PLIC_WORD(0x2004)&(1u<<8))!=0,3);
    cmd(CLEAR_FAULT,1);
    BLDC(RATE)=3750;
    BLDC(CCR_U)=BLDC(CCR_V)=BLDC(CCR_W)=3750;  /* left aligned, 50% */
    BLDC(MODE)=3;
    BLDC(HALL_CFG)=0x007e0004u;
    submit(COMMIT,1,1);
    check(BLDC(SEQ)==0x00010001u && BLDC(APPLIED)==1 && (BLDC(STATUS)&64u),4);
    expected_hall=1;
    uint32_t first=snapshot();
    check(BLDC(SNAP1)==EV_HALL,5);
    select_sector(first);
    cmd(CLEAR_IRQ,EV_HALL);
    cmd(SET_IRQ_MASK,EV_HALL|EV_BREAK|EV_PERIOD);
    next_cause=EV_PERIOD;
    cmd(START,0);
    set_csr(mie,MIE_MEIE);
    set_csr(mstatus,MSTATUS_MIE);
    await_event(1);
    static const uint8_t sequence[]={3,2,6,4,5,1};
    next_cause=EV_HALL;
    for (unsigned i=0;i<sizeof(sequence);++i) {
        expected_hall=sequence[i];
        GPIO_REG(GPIO_OUTPUT_VAL)=sequence[i];
        await_event(i+2);
        /* Observe an active PWM interval before generating another Hall edge.
           GPIO input samples are diagnostic only, never a control signal. */
        static const uint8_t expected_pair[] = {0,10,20,12,33,34,17};
        unsigned tries=0;
        while (((GPIO_REG(GPIO_INPUT_VAL)>>8)&63u)!=expected_pair[sequence[i]])
            check(++tries<1024,0x70+sequence[i]);
    }
    check(speed_samples==5,6);
    next_cause=EV_BREAK;
    GPIO_REG(GPIO_OUTPUT_VAL)=9;
    await_event(8);
    clear_csr(mstatus,MSTATUS_MIE);
    write_csr(mie,0);
    cmd(SET_IRQ_MASK,0);
    submit(STOP,1,8);
    check((snapshot()&0x01e00000u)==0x01800000u,7);
    check(!(GPIO_REG(GPIO_INPUT_VAL)&0x3f00u),8);
    puts_uart("BLDC_OK\r\n");
    for (;;) CPU_WAIT();
}
