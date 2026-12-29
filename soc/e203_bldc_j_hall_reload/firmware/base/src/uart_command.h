#ifndef BLDC_UART_COMMAND_H
#define BLDC_UART_COMMAND_H

#include <stdint.h>

// Storage limit for the diagnostic protocol, not a motor speed rating.
#define UART_RPM_MAX UINT16_MAX
#define UART_LINE_MAX 31

enum uart_cmd {
    UART_NONE, UART_RPM, UART_STATUS, UART_STOP, UART_HELP,
    UART_BAD_CMD, UART_BAD_RANGE, UART_TOO_LONG, UART_RX_LOST
};

struct uart_line {
    char data[UART_LINE_MAX + 1];
    unsigned length;
    enum uart_cmd discard;
};

// Start with a zeroed line. Pass -1 on a software FIFO overrun.
// Only a complete, valid RPM command writes *rpm.
enum uart_cmd uart_feed(struct uart_line *line, int byte, uint32_t *rpm);

#endif
