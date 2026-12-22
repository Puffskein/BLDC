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
    if (match(s, "STATUS")) return UART_STATUS;
    if (match(s, "STOP")) return UART_STOP;
    if (match(s, "HELP")) return UART_HELP;
    if (s[0]!='R' || s[1]!='P' || s[2]!='M' || s[3]!=' ') return UART_BAD_CMD;

    s += 4;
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
    return UART_RPM;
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
