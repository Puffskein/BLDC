#ifndef TIMER_WAIT_H
#define TIMER_WAIT_H
#include <stdint.h>
#include <platform.h>
#include <encoding.h>

/* Generic CLINT helpers. The caller supplies an absolute deadline. */
#ifndef TIMER_READ
#define TIMER_READ(offset) CLINT_REG(offset)
#endif
#ifndef TIMER_WRITE
#define TIMER_WRITE(offset, value) (CLINT_REG(offset) = (value))
#endif
#ifndef CPU_WAIT
#define CPU_WAIT() __asm__ volatile ("wfi" ::: "memory")
#endif

static inline void memory_barrier(void)
{
    __asm__ volatile ("" ::: "memory");
}

static inline uintptr_t irq_lock(void)
{
    uintptr_t previous = clear_csr(mstatus, MSTATUS_MIE);
    memory_barrier();
    return previous;
}

static inline void irq_restore(uintptr_t previous)
{
    memory_barrier();
    if (previous & MSTATUS_MIE) set_csr(mstatus, MSTATUS_MIE);
}

/* RV32: do not combine a low word with a high word from a different rollover. */
static inline uint64_t timer_now(void)
{
    uint32_t hi, lo, again;
    do {
        hi = TIMER_READ(CLINT_MTIME + 4);
        lo = TIMER_READ(CLINT_MTIME);
        again = TIMER_READ(CLINT_MTIME + 4);
    } while (hi != again);
    return ((uint64_t)hi << 32) | lo;
}

/* RV32 compare update: high=all-ones prevents a transient early deadline. */
static inline void timer_compare(uint64_t deadline)
{
    TIMER_WRITE(CLINT_MTIMECMP + 4, UINT32_MAX);
    TIMER_WRITE(CLINT_MTIMECMP, (uint32_t)deadline);
    TIMER_WRITE(CLINT_MTIMECMP + 4, (uint32_t)(deadline >> 32));
}

static inline void timer_stop(void)
{
    clear_csr(mie, MIE_MTIE);
    timer_compare(UINT64_MAX);
}

static inline void timer_schedule(uint64_t deadline)
{
    timer_compare(deadline);
    set_csr(mie, MIE_MTIE);
}

/* Caller holds global MIE=0, individual MEIE/MTIE stay enabled as appropriate.
 * E203 wfi_irq_req ignores global MIE: a pending enabled IRQ wakes WFI, then
 * restoring MIE enters the ISR. No ISR can consume an event between check/WFI.
 */
static inline void wait_if_idle(volatile uint32_t *events, uintptr_t previous)
{
    memory_barrier();
    if (*events == 0) CPU_WAIT();
    irq_restore(previous);
}
#endif
