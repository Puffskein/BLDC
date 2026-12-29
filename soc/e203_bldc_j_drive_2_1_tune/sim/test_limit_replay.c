/* Native replay of real guard RTL outputs. Synthetic Hall and ADC inputs.
 * Each prior request is assumed applied at the next control tick. */
#include <stdio.h>
#include <stdlib.h>
#include "motor_control.h"

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "FAIL replay case %u tick %u line %d: %s\n", s,k,__LINE__,#expr); \
    exit(1); } } while (0)

int main(void)
{
    static const unsigned hall[] = {5,4,6,2};
    static const char *const mode[] = {"IDLE","CHECK","STARTUP","RAMP","RUN","FAULT"};
    static const unsigned peak_ref[] = {0,159,160,240,1,1,1,0,160,599,0};
    static const unsigned action_ref[] = {0,0,1,2,0,0,0,0,1,2,0};
    static const unsigned ccr_ref[] = {120,130,130,100,110,120,120,123,123,93,98};
    unsigned s, k;
    puts("scenario,tick,peak_counts,action,trip,state,ref_rpm,rpm,applied_ccr,request_ccr,i_q8");
    for (s=1; s<=3; ++s) {
        struct motor m = {0};
        struct mc_feedback f = {5,0,0,0,0,0};
        const unsigned fault_tick = s==1 ? 4 : 11;
        k=0;
        CHECK(mc_target(&m,800) && mc_request(&m));
        mc_begin(&m,0);
        CHECK(m.state==MC_STARTUP && m.demand==ccr_ref[0]);
        for (k=1; k<=fault_tick+1; ++k) {
            unsigned test, tick, peak, action, trip;
            unsigned applied=m.demand, now=k*MC_PERIOD;
            CHECK(scanf("%u%u%u%u%u",&test,&tick,&peak,&action,&trip)==5);
            CHECK(test==s && tick==k);
            /* Three CW edges ~20 ms apart. Two fresh 125 rpm periods. */
            if (k<=6 && !(k%2) && k<fault_tick)
                CHECK(mc_edge(&f,k/2,hall[k/2],k>2,2000000u,now)==MC_OK);
            mc_step_limited(&m,&f,applied,now,action);
            printf("%u,%u,%u,%u,%u,%s,%u,%u,%u,%u,%d\n",
                   s,k,peak,action,trip,mode[m.state],(unsigned)m.reference,
                   (unsigned)m.rpm,applied,(unsigned)m.demand,(int)m.integral);
            if (k>=fault_tick) {
                CHECK(trip==1 && action==MC_CURRENT_TRIP);
                CHECK(peak==((k==fault_tick && s!=3) ? 600u : 0u));
                CHECK(m.state==MC_FAULT && m.fault==MC_CURRENT);
                CHECK(!m.demand && !m.target && !m.integral);
                CHECK(!mc_clear(&m,!trip) && !mc_request(&m));
                continue;
            }
            CHECK(!trip && peak==peak_ref[k] && action==action_ref[k]);
            CHECK(m.demand==ccr_ref[k] && !m.fault);
            if (k<6) {
                CHECK(m.state==MC_STARTUP && !m.integral && !m.valid);
            } else {
                CHECK(m.state==MC_RAMP && m.valid && m.rpm==125);
                CHECK(m.reference==125+(800-125)*(k-6)/300);
                if (k==6) CHECK(m.demand==applied && m.integral==120*MC_Q);
                if (k==7) CHECK(m.integral==120*MC_Q+2*MC_KI_TS);
                if (k==8 || k==9) {
                    int p=MC_KP*((int)m.reference-(int)m.rpm);
                    CHECK(m.integral+p==(int)m.demand*MC_Q);
                }
                if (k==10) CHECK(m.integral==93*MC_Q-6*MC_KP+9*MC_KI_TS);
            }
        }
    }
    CHECK(scanf(" %u",&k)==EOF);
    puts("PASS native replay, 29 ticks, STARTUP and RAMP hold/reduce, PI tracking, two trips and one stale fault");
    return 0;
}
