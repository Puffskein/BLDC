/* Native controller replay of the decisions.txt produced by tb_sync_start.
 * The HDL advances every carrier frame. Here each frame represents one
 * MC_PERIOD of controller time. No Hall edge is needed before tick six. */
#include <stdio.h>
#include "motor_control.h"

int main(void)
{
    unsigned s, k, test, tick, peak, action, applied, request;
    for (s=1; s<=2; ++s) {
        struct motor m = {0};
        struct mc_feedback feedback = {0};
        if (!mc_target(&m,800) || !mc_request(&m)) return 1;
        mc_begin(&m,0);
        for (k=1; k<=6; ++k) {
            if (scanf("%u%u%u%u%u%u", &test, &tick, &peak, &action, &applied, &request)!=6 ||
                test!=s || tick!=k || m.state!=MC_STARTUP || applied!=m.demand) return 2;
            /* These are synthetic counts used only in the SV fixture. */
            if (action != (peak>=600 ? 3u : peak>=240 ? 2u : peak>=160 ? 1u : 0u)) return 3;
            mc_step_limited(&m, &feedback, applied, k*MC_PERIOD, action);
            if (m.demand!=request || (k<6 && m.fault!=MC_OK) ||
                (k==6 && (m.state!=MC_FAULT || m.demand || m.fault!=MC_CURRENT))) {
                fprintf(stderr,"FAIL sync replay scenario %u tick %u\n", s,k);
                return 4;
            }
        }
    }
    if (scanf(" %u",&test)!=EOF) return 5;
    puts("PASS C sync_start: 12 RTL decisions and demands match mc_step_limited, both MC_CURRENT faults");
    return 0;
}
