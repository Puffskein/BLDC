/* CPU-base smoke firmware, NOT a motor-control application.
 * It verifies UART, explicit mtvec setup and two CLINT/WFI wakeups.
 * No motor pin or motor-control register is accessed.
 */
#include <stdint.h>
#include <platform.h>
#include <board.h>
#include <encoding.h>
#include <plic/plic_driver.h>
#include "timer_wait.h"

extern void trap_entry(void);
static volatile uint32_t timer_events;
static plic_instance_t plic;

static void uart_puts(const char *text)
{
    while (*text) {
        while (UART0_REG(UART_REG_TXFIFO) & UINT32_C(0x80000000)) {}
        UART0_REG(UART_REG_TXFIFO) = (uint8_t)*text++;
    }
}

void handle_m_time_interrupt(void)
{
    timer_stop();
    timer_events = 1;
}

int main(void)
{
    clear_csr(mstatus, MSTATUS_MIE);
    write_csr(mie, 0);
    // Do not depend on a particular Newlib version calling _init().
    write_csr(mtvec, (uintptr_t)&trap_entry);
    timer_stop();

    GPIO_REG(GPIO_OUTPUT_EN) = 0;
    GPIO_REG(GPIO_INPUT_EN) = IOF0_UART0_MASK;
    GPIO_REG(GPIO_RISE_IE) = 0;
    GPIO_REG(GPIO_FALL_IE) = 0;
    GPIO_REG(GPIO_HIGH_IE) = 0;
    GPIO_REG(GPIO_LOW_IE) = 0;
    GPIO_REG(GPIO_IOF_SEL) &= ~IOF0_UART0_MASK;
    GPIO_REG(GPIO_IOF_EN) = IOF0_UART0_MASK;
    UART0_REG(UART_REG_DIV) = SYSTEM_CLK_FREQ / 115200u - 1u;
    UART0_REG(UART_REG_TXCTRL) = UART_TXEN;
    UART0_REG(UART_REG_RXCTRL) = UART_RXEN;
    UART0_REG(UART_REG_IE) = 0;
    PLIC_init(&plic, PLIC_CTRL_ADDR, PLIC_NUM_INTERRUPTS, PLIC_NUM_PRIORITIES);
    uart_puts("BLDC_BASE_READY\r\n");

    set_csr(mstatus, MSTATUS_MIE);
    for (unsigned i = 0; i < 2; ++i) {
        uintptr_t previous = irq_lock();
        timer_events = 0;
        timer_schedule(timer_now() + UINT64_C(36)); // approximately 1.024 ms
        // Sleep with global MIE=0 so an ISR cannot consume the wake event
        // between the flag check and WFI. E203 wakes on the enabled local IRQ.
        wait_if_idle(&timer_events, previous);
        // Wakeup precedes ISR completion. Leave MIE enabled until the ISR
        // publishes the event; repeatedly locking here can starve trap entry.
        // A spurious wake is also tolerated: this one-shot timer remains armed.
        while (timer_events == 0) memory_barrier();
    }
    uart_puts("BASE_TIMER_WFI_OK\r\n");
    // No periodic test work remains; the BLDC application replaces this loop.
    for (;;) CPU_WAIT();
}
