#ifndef BLDC_ADC_UNITS_H
#define BLDC_ADC_UNITS_H
#include <stdint.h>

/* Display only. 3300 mV / (4096 codes * 50 V/V * 0.1 ohm)
 * = 165/1024 mA per code. Magnitude is at most 4095 codes.
 * Round magnitude to 0.01 mA before restoring the sign. No trip uses mA. */
static inline int32_t adc_nominal_centi_ma(int32_t delta)
{
    uint32_t mag = delta < 0 ? (uint32_t)-delta : (uint32_t)delta;
    int32_t scaled = (int32_t)((mag * 16500u + 512u) / 1024u);
    return delta < 0 ? -scaled : scaled;
}
#endif
