// Tang Primer 25K CPU base. Only UART GPIO16/17 are connected at board level.
#ifndef _HBIRD_E200_H
#define _HBIRD_E200_H
#include <stdint.h>

// The hardware RTC is exactly 20 MHz / 512 = 39062.5 Hz.
// RTC_FREQ is the inherited integer-frequency API.
#define RTC_FREQ          39062
#define SYSTEM_CLK_FREQ   20000000

void write_hex(int fd, unsigned long int hex);
#endif
