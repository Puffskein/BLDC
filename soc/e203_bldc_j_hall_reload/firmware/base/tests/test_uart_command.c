/* Host unit test. Also keep invalid inputs out of the firmware target. */
#include "uart_command.h"
#include <assert.h>
#include <stdio.h>

static struct uart_line line;
static uint32_t rpm;

static void partial(const char *s)
{
    uint32_t prev = rpm;
    while (*s) {
        assert(uart_feed(&line, (unsigned char)*s++, &rpm) == UART_NONE);
        assert(rpm == prev);
    }
}

static void check(const char *s, enum uart_cmd op, uint32_t expected)
{
    partial(s);
    assert(uart_feed(&line, '\r', &rpm) == op);
    assert(rpm == expected);
    assert(uart_feed(&line, '\n', &rpm) == UART_NONE);
    assert(rpm == expected);
}

int main(void)
{
    check("  \t", UART_NONE, 0);
    check("  rPm\t001200  ", UART_RPM, 1200);
    check("rpm 65535", UART_RPM, 65535);
    check("RPM 65536", UART_BAD_RANGE, 65535);
    check("RPM 4294967296", UART_BAD_RANGE, 65535);
    const char *bad[] = {"R", "RP", "RPM", "RPM  ", "RPM12", "RPM +1", "RPM -1",
                         "RPM 1.2", "RPM 1 2", "RPM 10x", "STOP NOW", "START", "STATUS?"};
    for (unsigned i=0; i<sizeof(bad)/sizeof(*bad); ++i)
        check(bad[i], UART_BAD_CMD, 65535);

    for (int i=0; i<UART_LINE_MAX-4; ++i) partial(" ");
    check("stop", UART_STOP, 65535);
    for (int i=0; i<UART_LINE_MAX-3; ++i) partial(" ");
    check("STOP", UART_TOO_LONG, 65535);
    check("STATUS", UART_STATUS, 65535);
    partial("RPM 2");
    assert(uart_feed(&line, 0, &rpm) == UART_NONE);
    check("0", UART_BAD_CMD, 65535);
    check("\245RPM 8", UART_BAD_CMD, 65535);
    partial("RPM 2");
    assert(uart_feed(&line, -1, &rpm) == UART_NONE);
    check("RPM 100", UART_RX_LOST, 65535);
    check(" hElP ", UART_HELP, 65535);
    partial("RPM 0");
    assert(uart_feed(&line, '\n', &rpm) == UART_RPM);
    assert(rpm == 0);
    puts("PASS UART parser: delimiters, bounds, malformed lines, overflow and recovery");
    return 0;
}
