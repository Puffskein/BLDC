/* Internal diagnostic wiring only. No phase requests reach board pins. */
#include <stdint.h>
#include <platform.h>
#include <board.h>
#include <encoding.h>
#include "bldc.h"
#include "timer_wait.h"
#include "uart_command.h"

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

/* One producer (UART0 ISR), one consumer (foreground with MIE masked).
 * With RX watermark zero, IP.RXWM reports nonempty without popping.
 * Only this ISR reads RXFIFO, once per available byte. */
enum { RX_SIZE = 64 };
static volatile uint8_t rx_ring[RX_SIZE];
static volatile unsigned rx_head, rx_tail, rx_lost;

static void uart_rx_irq(void)
{
    while (UART0_REG(UART_REG_IP) & UART_IP_RXWM) {
        uint32_t word = UART0_REG(UART_REG_RXFIFO);
        if (rx_head - rx_tail == RX_SIZE) {
            rx_lost = 1;
        } else {
            rx_ring[rx_head % RX_SIZE] = (uint8_t)word;
            ++rx_head;
        }
    }
}

static int uart_next(void)
{
    for (;;) {
        uintptr_t prev = irq_lock();
        if (rx_lost) {
            rx_tail = rx_head;
            rx_lost = 0;
            irq_restore(prev);
            return -1;
        }
        if (rx_head != rx_tail) {
            int byte = rx_ring[rx_tail % RX_SIZE];
            ++rx_tail;
            irq_restore(prev);
            return byte;
        }
        // MEIE wakes E203 even with global MIE masked. Restore MIE to
        // service the pending interrupt before inspecting the queue again.
        CPU_WAIT();
        irq_restore(prev);
    }
}

void handle_m_ext_interrupt(void)
{
    uint32_t id = PLIC_WORD(0x200004);
    if (id == PLIC_INT_UART0_BASE) {
        uart_rx_irq();
        PLIC_WORD(0x200004) = id;
        return;
    }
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

static void put_number(uint32_t n)
{
    char buf[11];
    char *p = buf + sizeof(buf);
    *--p = 0;
    do {
        *--p = (char)('0' + n % 10u);
        n /= 10u;
    } while (n);
    puts_uart(p);
}

/* After the diagnostic sequence, Break stays asserted. Only this foreground
 * task can issue SNAP and STOP. No UART command starts or rearms the bridge. */
static void console(void)
{
    struct uart_line line = {0};
    uint32_t target_rpm = 0, value = 0;
    PLIC_WORD(0x2004) = 0;  // self-test IRQ 40 has been serviced and masked
    PLIC_WORD(4u * PLIC_INT_UART0_BASE) = 1;
    PLIC_WORD(0x2000) = 1u << PLIC_INT_UART0_BASE;
    UART0_REG(UART_REG_IE) = UART_IP_RXWM; // RX watermark = 0
    set_csr(mie,MIE_MEIE);
    set_csr(mstatus,MSTATUS_MIE);
    puts_uart("BLDC_OK\r\n");

    for (;;) {
        enum uart_cmd op = uart_feed(&line, uart_next(), &value);
        if (op == UART_RPM && value == 0) op = UART_STOP;
        switch (op) {
        case UART_NONE:
            break;
        case UART_RPM:
            target_rpm = value;
            puts_uart("OK RPM ");
            put_number(target_rpm);
            puts_uart("\r\n");
            break;
        case UART_STATUS: {
            uint32_t s = snapshot();
            puts_uart("TARGET=");
            put_number(target_rpm);
            puts_uart(" RUN=");
            put_number((s >> 21) & 1u);
            puts_uart(" FAULT=");
            put_number((s >> 24) & 15u);
            puts_uart("\r\n");
            break;
        }
        case UART_STOP:
            target_rpm = 0;
            submit(STOP,1,8);
            check(!(snapshot() & (1u << 21)),0x81);
            puts_uart("OK STOP\r\n");
            break;
        case UART_HELP:
            puts_uart("RPM 0..65535 | STATUS | STOP | HELP\r\n");
            break;
        case UART_BAD_RANGE: puts_uart("ERR RANGE\r\n"); break;
        case UART_TOO_LONG:  puts_uart("ERR LONG\r\n"); break;
        case UART_RX_LOST:   puts_uart("ERR RX\r\n"); break;
        case UART_BAD_CMD:   puts_uart("ERR CMD\r\n"); break;
        }
    }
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
    UART0_REG(UART_REG_DIV)=BOARD_UART_DIV;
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
    console();
}
