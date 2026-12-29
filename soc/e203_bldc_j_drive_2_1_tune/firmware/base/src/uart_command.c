#include "uart_command.h"

static int match(const char *s, const char *word)
{
    while (*word && *s == *word) {
        ++s;
        ++word;
    }
    return !*s && !*word;
}

static enum uart_cmd parse(char *s, uint32_t *rpm)
{
    while (*s == ' ') ++s;
    if (!*s) return UART_NONE;
    if (match(s, "SELFTEST")) return UART_SELFTEST;
    if (match(s, "TESTSTAT")) return UART_TESTSTAT;
    if (match(s, "TESTRESET")) return UART_TESTRESET;
    if (match(s, "GUARD")) return UART_GUARD;
    if (match(s, "GUARDSTAT")) return UART_GUARDSTAT;
    if (match(s, "TRIPTEST")) return UART_TRIPTEST;
    if (match(s, "DRYRUN")) return UART_DRYRUN;
    if (match(s, "DRYSTAT")) return UART_DRYSTAT;
    if (match(s, "ADC")) return UART_ADC;
    if (match(s, "ZERO")) return UART_ZERO;
    if (match(s, "CURRENT")) return UART_CURRENT;
    if (match(s, "ADCSTAT")) return UART_ADCSTAT;
    if (match(s, "STATUS")) return UART_STATUS;
    if (match(s, "STOP")) return UART_STOP;
    if (match(s, "HELP")) return UART_HELP;
    if (match(s, "VERSION")) return UART_VERSION;
    if (match(s, "HALL")) return UART_HALL;
    if (match(s, "PI")) return UART_PI;
    if (match(s, "START")) return UART_START;
    if (match(s, "CLEAR")) return UART_CLEAR;
    if (match(s, "TRACE")) return UART_TRACE;
    if (match(s, "TRACEBAD")) return UART_TRACEBAD;
    if (match(s, "TRACEPEAK")) return UART_TRACEPEAK;
    if (match(s, "HISTORY")) return UART_HISTORY;
    if (match(s,"LIMITSTAT")) return UART_LIMITSTAT;
    if (match(s,"LIMITRESET")) return UART_LIMITRESET;
    if (match(s,"STARTSTAT")) return UART_STARTSTAT;
    if (match(s,"STARTPEAK")) return UART_STARTPEAK;
    if (match(s,"STARTLOG")) return UART_STARTLOG;
    if (match(s,"LIMITLOG")) return UART_LIMITLOG;
    enum uart_cmd code = UART_RPM;
    if (s[0]=='R' && s[1]=='P' && s[2]=='M' && s[3]==' ') s+=4;
    else if (s[0]=='L' && s[1]=='I' && s[2]=='M' && s[3]=='I' && s[4]=='T' &&
             (s[5]=='1' || s[5]=='2') && s[6]==' ') {
        code = s[5]=='1' ? UART_LIMIT1 : UART_LIMIT2;
        s+=7;
    } else return UART_BAD_CMD;
    while (*s == ' ') ++s;
    if (!*s) return UART_BAD_CMD;
    uint32_t n = 0;
    while (*s) {
        if (*s < '0' || *s > '9') return UART_BAD_CMD;
        // n is bounded at each step, even for a long decimal input.
        n = 10u*n + (unsigned)(*s++ - '0');
        if (n > UART_RPM_MAX) return UART_BAD_RANGE;
    }
    *rpm = n;
    return code;
}

enum uart_cmd uart_feed(struct uart_line *line, int byte, uint32_t *rpm)
{
    if (byte == '\r' || byte == '\n') {
        enum uart_cmd result = line->discard;
        if (!result) {
            unsigned len = line->length;
            while (len && line->data[len-1] == ' ') --len;
            line->data[len] = 0;
            result = parse(line->data, rpm);
        }
        line->length = 0;
        line->discard = UART_NONE;
        return result;
    }
    // Never treat the tail of a corrupt or truncated line as a new command.
    if (byte < 0) line->discard = UART_RX_LOST;
    if (line->discard) return UART_NONE;
    if (byte == '\t') byte = ' ';
    if (byte >= 'a' && byte <= 'z') byte -= 'a' - 'A';
    if (byte < ' ' || byte > '~') line->discard = UART_BAD_CMD;
    else if (line->length == UART_LINE_MAX) line->discard = UART_TOO_LONG;
    else line->data[line->length++] = (char)byte;
    return UART_NONE;
}
