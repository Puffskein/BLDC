#ifndef BLDC_UART_COMMAND_H
#define BLDC_UART_COMMAND_H

#include <stdint.h>

// Storage limit for the diagnostic protocol, not a motor speed rating.
#define UART_RPM_MAX UINT16_MAX
#define UART_LINE_MAX 31

enum uart_cmd {
    UART_NONE, UART_RPM, UART_STATUS, UART_STOP, UART_HELP,
    UART_HALL, UART_VERSION, UART_PI, UART_START, UART_CLEAR,
    UART_ADC, UART_ZERO, UART_CURRENT, UART_ADCSTAT,
    UART_SELFTEST, UART_TESTSTAT, UART_TESTRESET,
    UART_GUARD, UART_GUARDSTAT, UART_TRIPTEST, UART_DRYRUN, UART_DRYSTAT,
    UART_TRACE, UART_TRACEBAD, UART_TRACEPEAK, UART_HISTORY,
    UART_LIMITSTAT, UART_LIMIT1, UART_LIMIT2, UART_LIMITRESET,
    UART_STARTSTAT, UART_STARTPEAK, UART_STARTLOG, UART_LIMITLOG,
    UART_BAD_CMD, UART_BAD_RANGE, UART_TOO_LONG, UART_RX_LOST
};

struct uart_line {
    char data[UART_LINE_MAX + 1];
    unsigned length;
    enum uart_cmd discard;
};

// Start with a zeroed line. Pass -1 on a software FIFO overrun.
// Only a complete, valid RPM or LIMITn command writes *rpm.
enum uart_cmd uart_feed(struct uart_line *line, int byte, uint32_t *rpm);

#endif
