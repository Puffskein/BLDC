// Tang Primer 25K CPU base. Only UART GPIO16/17 are connected at board level.
#ifndef _HBIRD_E200_H
#define _HBIRD_E200_H
#include <stdint.h>

// Primer 25K CLKOUT0 drives the CPU, ICB and UART.
#define SYSTEM_CLK_FREQ   20000000
#define RTC_DIVIDER       512
// The RTC is exactly 39062.5 Hz (25.6 us/tick). The BSP API returns whole Hz.
#define RTC_FREQ          (SYSTEM_CLK_FREQ / RTC_DIVIDER)

// The UART counts down through zero. Round clocks per bit before subtracting 1.
#define BOARD_UART_BAUD   115200
#define BOARD_UART_DIV    ((SYSTEM_CLK_FREQ + BOARD_UART_BAUD / 2) / BOARD_UART_BAUD - 1)

void write_hex(int fd, unsigned long int hex);
#endif
