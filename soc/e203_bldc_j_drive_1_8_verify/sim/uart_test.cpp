// Pin stimulus and passive observations only. No force, memory writes or backdoor Hall/RPM.
#include "Vloop.h"
#include <array>
#include <chrono>
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <string>
#include <cstring>
#include <algorithm>
#include <filesystem>

using u64 = unsigned long long;
static u64 ns=0;
double sc_time_stamp() {return double(ns)*1000.;} // Verilator precision 1 ps
static void check(bool ok,const char *reason) {
    if (!ok) {
        std::fprintf(stderr,"FAIL at %llu ns: %s\n",ns,reason);
        std::exit(1);
    }
}


struct Uart {
    // Host is 115200 8N1. DUT divider is 174 bus clocks. Sample TX at bit centres.
    std::string sent, line, last;
    u64 begin=0, sample=0;
    int bits=0, acc=0, answers=0;
    void send(std::string s) {
        check(sent.empty(),"overlapping UART requests"); sent=s; begin=ns;
        std::printf("TX %llu ns: %s",ns,s.c_str()); std::fflush(stdout);
    }
    unsigned rx() {
        if(sent.empty())return 1;
        unsigned pos=unsigned((ns-begin)*115200/1000000000ULL);
        if(pos>=sent.size()*10) { sent.clear(); return 1; }
        unsigned i=pos%10;
        return i==0?0:i==9?1:(sent[pos/10]>>(i-1))&1;
    }
    bool idle_seen=false;
    void listen(unsigned level) {
        // TX can be low until firmware selects UART on the GPIO mux.
        if(ns<2000000)return;
        if(!idle_seen){ idle_seen=(level!=0); return; }
        if(!sample) {
            if(!level) {sample=ns+13050; bits=0; acc=0;}
            return;
        }
        if(ns<sample)return;
        if(bits<8) {acc|=level<<bits++; sample+=8700; return;}
        check(level==1,"UART stop");
        sample=0;
        if(acc=='\r')return;
        if(acc!='\n'){line+=char(acc);return;}
        std::printf("RX %llu ns: %s\n",ns,line.c_str()); std::fflush(stdout);
        last = line;
        ++answers;
        line.clear();
    }
};

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    Vloop d;
    Uart uart;
    d.hall_pad=0; d.rst=1; d.rx=1; d.brk=0; d.adc_din=0;
    d.clk50=0; d.sys20=0; d.motor100=0; d.eval();
    // Single-wire ADS7866 data for each phase. No backdoor writes to DUT.
    unsigned u=0, v=0, w=0, bits=0, frames=0;
    unsigned hu=0, hv=0, hw=0;
    unsigned tests_started=0, tests_tripped=0;
    bool busy=false, tripped=false;
    // Keep only changes from the first 500 us after the first self-test.
    // Times are simulator ns. No backdoor stimulus or reconstructed CCR.
    FILE *wave=std::fopen("soc_samples.txt","w");
    check(wave!=nullptr,"wave output");
    const std::string scenario=argc==2 ? argv[1] : "";
    const bool drive=scenario=="--drive-stop" || scenario=="--drive-s2" ||
                     scenario=="--drive-trip" || scenario=="--drive-hall" ||
                     scenario=="--drive-reset" || scenario=="--drive-watchdog" ||
                     scenario=="--drive-stall" || scenario=="--drive-limit" || scenario=="--drive-run";
    const bool integration=drive || scenario=="--live" || scenario=="--inject" ||
                           scenario=="--timeout" || scenario=="--s2" || scenario=="--inject-run";
    FILE *samples=scenario=="--live" ? std::fopen("live_samples.txt","w") : nullptr;
    if (scenario=="--live") check(samples!=nullptr,"open live waveform");
    FILE *driven=drive ? std::fopen("drive_samples.txt","w") : nullptr;
    if(drive) check(driven!=nullptr,"open drive waveform");
    std::array<unsigned,26> last_drive{};
    std::array<unsigned,18> sampled{};
    bool pins_requested=false;
    unsigned sectors=0, seen_h=0, seen_l=0, old_h=0, old_l=0;
    u64 first_rise=0, first_fall=0, second_rise=0;
    u64 hi_off[3]={}, lo_off[3]={};
    bool reset_held=false, pause_bus=false;
    // Independent check of the measured CW table (bit 0 U, bit 1 V, bit 2 W).
    const unsigned high_mask[]={0,2,1,1,4,2,4,0}, low_mask[]={0,4,2,4,1,1,2,0};
    bool permit=false, saw_hi=false, saw_lo=false;
    u64 origin=0, run_at=0, trip_at=0;
    unsigned acks=0;
    bool ack_d=false;
    std::array<uint32_t,11> last{};
    // Optional long simulation. Supply a deterministic train of Hall pin edges,
    // independent of controller outputs, not a mechanical plant model.
    u64 next_edge=0, time_limit=scenario=="--drive-run"?3500000000ULL:420000000ULL;
    unsigned edge_number=0;
    auto step = [&]() {
        ns+=5;
        check(ns<time_limit,"test timeout");
        if(next_edge && ns>=next_edge) {
            const unsigned cw[]={4,6,2,3,1,5};
            d.hall_pad=cw[edge_number++%6];
            const u64 elapsed=ns-run_at;
            const unsigned rpm=elapsed<=50000000?250:
                250+unsigned(std::min(550ULL,550*(elapsed-50000000)/3000000000ULL));
            next_edge=ns+10ULL*(250000000u/rpm);
        }
        if(ns==2000) d.rst=0;
        bool cs0=d.nsel, sck0=d.sck;
        d.rx=uart.rx();
        d.clk50=(ns/10)%2; d.sys20=pause_bus?0:(ns/25)%2; d.motor100^=1;
        d.eval();
        if(cs0 && !d.nsel) {bits=0; d.adc_din=0; hu=u; hv=v; hw=w;}
        if(!d.nsel && !d.sck && sck0) {
            ++bits;
            check(bits<=16,"too many ADC clocks");
            if(bits==3) { ++frames; hu=u; hv=v; hw=w; }
            if(bits<16)
                d.adc_din=((hu>>(15-bits))&1) | (((hv>>(15-bits))&1)<<1) | (((hw>>(15-bits))&1)<<2);
            else d.adc_din=0;
        }
        if(!cs0 && d.nsel && frames) check(bits==16,"truncated frame");
        if(!reset_held) uart.listen(d.tx);
        bool b=(d.test_stat&1)!=0, t=(d.test_stat&8)!=0;
        if (b && !busy) ++tests_started;
        if (t && !tripped) ++tests_tripped;
        busy=b; tripped=t;
        if (b && !origin) origin=ns;
        if (origin && ns-origin<=500000) {
            std::array<uint32_t,11> row={d.test_stat,d.replay_state,d.replay_fault,d.sim_ccr,
                d.limited_ticks,d.ccr,d.ccr_v,d.ccr_w,d.running,d.hp,d.lp};
            if (row!=last || ns==origin+500000) {
                std::fprintf(wave,"%llu",ns);
                for(auto v:row) std::fprintf(wave," %u",v);
                std::fprintf(wave,"\n");
                last=row;
            }
        }
        if (b || t) check(!d.ccr && !d.ccr_v && !d.ccr_w,"test wrote motor CCR");

        if (!pins_requested)
            check(!d.oe && !d.hp && !d.lp,"idle, diagnostic or rejected request reached gate pads");
        if (drive) {
            check(!(d.hp&d.lp),"opposed gates on same leg");
            if (d.hp || d.lp) {
                check(d.oe && d.running && !d.adc_trip && !d.motor_trip && !d.brk && !d.rst &&
                      !d.fault && (d.guard_stat&1),"gate without protected run");
                check(d.phase_ok && d.hall && d.hall<7,"pin active with invalid sector");
                check((!d.hp || d.hp==high_mask[d.hall]) && (!d.lp || d.lp==low_mask[d.hall]),
                      "wrong CW gate pair");
                if(d.hp && d.lp) sectors|=(1u<<d.hall);
                seen_h|=d.hp; seen_l|=d.lp;
            }
            check(d.hp==(d.oe?d.hi:0) && d.lp==(d.oe?d.lo:0),"active-high pad mapping");
            if (d.oe) check(pins_requested && d.running,"unrequested physical run");
            if (d.hp && !old_h) {
                if(!first_rise) first_rise=ns;
                else if(!second_rise) second_rise=ns;
            }
            if (!d.hp && old_h && !first_fall) first_fall=ns;
            if(d.hp!=old_h || d.lp!=old_l) {
                for(unsigned k=0;k<3;++k) {
                    const unsigned bit=1u<<k;
                    if((old_h&bit) && !(d.hp&bit)) hi_off[k]=ns;
                    if((old_l&bit) && !(d.lp&bit)) lo_off[k]=ns;
                    if((d.hp&bit) && !(old_h&bit) && lo_off[k])
                        check(ns-lo_off[k]>=1000,"low-to-high dead time");
                    if((d.lp&bit) && !(old_l&bit) && hi_off[k])
                        check(ns-hi_off[k]>=1000,"high-to-low dead time");
                }
                old_h=d.hp; old_l=d.lp;
            }
        }
        if(ns>2200000 && !permit) check(!d.running && !d.hi && !d.lo,"unexpected internal run");
        if (integration) {
            const auto g=d.guard_stat;
            check((g>>20)==0xa18 && (drive || (g&32)),"wrong guard ID or lock");
            check(!(d.hi&d.lo),"overlapping internal gates");
            if (d.running && !run_at) run_at=ns;
            if (d.adc_trip && !trip_at) trip_at=ns;
            if (d.adc_trip || d.brk || d.motor_trip)
                check(!d.hi && !d.lo,"BREAK did not inhibit gates in the same simulation sample");
            if (trip_at) check(d.adc_trip,"trip lost");
            if (d.running) check((g&1)!=0,"running without armed guard");
            saw_hi|=(d.hi!=0); saw_lo|=(d.lo!=0);
            if (d.adc_ack && !ack_d) {
                ++acks;
                std::printf("ACK %llu ns: peak=%u level=%u applied_CCR=%u\n",
                            ns,(g>>8)&4095,(g>>3)&3,d.ccr);
            }
            ack_d=d.adc_ack;
            if (driven) {
                std::array<unsigned,26> row={u,v,w,d.adc_frame,g&1,(g>>8)&4095,(g>>3)&3,d.adc_ack,
                    d.adc_trip,d.motor_trip,d.fault,d.running,d.ccr,d.hi,d.lo,d.oe,d.hp,d.lp,
                    d.hall_pad,d.hall,d.phase_ok,d.phase,d.brk,d.rst,(g>>5)&1,unsigned(pause_bus)};
                if(row!=last_drive) {
                    std::fprintf(driven,"%llu",ns);
                    for(auto a:row) std::fprintf(driven," %u",a);
                    std::fprintf(driven,"\n");
                    last_drive=row;
                }
            }
            if (samples) {
                const std::array<unsigned,18> row={u,v,w,d.adc_frame,g&1,(g>>8)&4095,
                    (g>>3)&3,d.adc_ack,d.adc_trip,d.motor_trip,d.fault,d.running,d.ccr,
                    d.hi,d.lo,d.oe,d.hp,d.lp};
                if(row!=sampled) {
                    std::fprintf(samples,"%llu",ns);
                    for (auto v:row) std::fprintf(samples," %u",v);
                    std::fprintf(samples,"\n");
                    sampled=row;
                }
            }
        }
    };
    auto wait_ns = [&](u64 count) {
        u64 end=ns+count;
        while(ns<end) step();
    };
    auto request = [&](std::string cmd) {
        int before=uart.answers;
        if(!cmd.empty()) uart.send(cmd+"\n");
        u64 end=ns+15000000;
        while(uart.answers==before) {step(); check(ns<end,"no response");}
        wait_ns(12000);
        return uart.last;
    };
    auto expect = [&](std::string cmd, std::string result) {
        check(request(cmd)==result,("wrong response to "+cmd+", expected "+result).c_str());
    };
    expect("","READY");
    expect("version","FW=J-DRIVE-1.8-VERIFY BOARD=19 PWM=GUARDED PP=4 CAL=NO DT=100");
    expect("STATUS","STATE=IDLE TARGET=0 REF=0 RPM=0 VALID=0 CCR=0 FAULT=0");
    if (integration) {
        const std::string idle="STATE=IDLE TARGET=0 REF=0 RPM=0 VALID=0 CCR=0 FAULT=0";
        const std::string fault="STATE=FAULT TARGET=0 REF=0 RPM=0 VALID=0 CCR=0 FAULT=";
        expect("GUARD","ERR GUARD");
        if(drive) expect("START","ERR START");
        expect("TRIPTEST","ERR TRIPTEST");
        expect("DRYRUN","ERR DRYRUN");
        u=v=w=2048;
        expect("ZERO","OK ZERO PENDING");
        wait_ns(1600000);
        if (scenario=="--inject-run") {
            v=2008;
            wait_ns(100000);
            v=2048;
            expect("GUARD","ERR GUARD"); // unconsumed HOLD peak must block arm
            expect("GUARDSTAT","ARM=0 OK=0 TRIP=0 LEVEL=1 INJECT=0 PEAK=40 PWM=LOCKED");
            expect("ZERO","OK ZERO PENDING");
            wait_ns(1600000);
        }
        expect("GUARD","OK GUARD");
        expect("GUARDSTAT","ARM=1 OK=1 TRIP=0 LEVEL=0 INJECT=0 PEAK=0 PWM=LOCKED");
        expect("ZERO","ERR ZERO");
        expect("START","ERR START");
        expect("GUARD","ERR GUARD");
        expect("SELFTEST","ERR STATE");
        expect("DRYRUN","ERR DRYRUN");
        if (drive) {
            expect("RPM 800","OK RPM 800");
            expect("START","ERR HALL"); // invalid Hall cannot start a calibrated and armed CPU
            d.hall_pad=5;
            wait_ns(500000);
            permit=pins_requested=true;
            expect("START","OK START");
            check(run_at && d.running && d.oe && (d.guard_stat&32)==0 && d.ccr==120 &&
                  seen_h==2 && seen_l==1 && sectors==(1u<<5),"H5 initial pin output");
            check(first_fall-first_rise==600 && second_rise-first_rise==100000,
                  "initial post-dead-time pulse width or period");
            std::printf("START running=%llu ns, pulse=%llu ns period=%llu ns\n",
                        run_at,first_fall-first_rise,second_rise-first_rise);
            auto until=[&](u64 dt) {
                check(ns<run_at+dt,"test timing"); wait_ns(run_at+dt-ns);
            };
            if(scenario=="--drive-stop") {
                auto g=request("GUARDSTAT");
                check(g.starts_with("ARM=1 ") && g.ends_with(" TRIP=0 LEVEL=0 INJECT=0 PEAK=0 PWM=ACTIVE"),"active guard report");
                check(request("ADCSTAT").ends_with(" TRIP=0 LIMIT=ON PWM=ACTIVE"),"active ADC report");
                expect("TESTRESET","ERR STATE");
                expect("START","ERR START");
                expect("DRYRUN","ERR DRYRUN");
                // Six edges at 10 ms spacing. The model feeds no speed register,
                // so 250 rpm must be obtained by the real Hall timer and CPU.
                unsigned step_count=0;
                for(unsigned hall: {4u,6u,2u,3u,1u,5u}) {
                    until(25000000 + step_count*10000000ULL);
                    d.hall_pad=hall;
                    wait_ns(500000);
                    check(d.running && d.hall==hall && d.phase_ok &&
                          (sectors&(1u<<hall)),"new CW sector never driven");
                    std::printf("SECTOR %llu ns: Hall=%u high=%u low=%u CCR=%u\n",
                                ns,hall,high_mask[hall],low_mask[hall],d.ccr);
                    ++step_count;
                }
                until(85000000);
                check(acks>=8 && d.running && d.oe && d.speed_ok && d.ticks==1000000 &&
                      seen_h==7 && seen_l==7 && sectors==0x7e,"all phases, Hall timing and run beyond DRYRUN");
                auto status=request("STATUS");
                check(status.starts_with("STATE=RAMP TARGET=800 REF=") &&
                      status.find(" RPM=250 VALID=1 CCR=")!=std::string::npos &&
                      status.ends_with(" FAULT=0"),"CPU PI handover");
                expect("STOP","OK STOP");
                permit=pins_requested=false;
                check(!d.running && !d.oe && !d.hp && !d.lp && !(d.guard_stat&1) && !d.adc_trip,"STOP disarms");
                expect("STATUS",idle);
                expect("RPM 800","OK RPM 800");
                expect("START","ERR START"); // a fresh target cannot re-arm
                expect("STOP","OK STOP");
                expect("GUARD","OK GUARD");
                expect("RPM 800","OK RPM 800");
                permit=true;
                expect("DRYRUN","OK DRYRUN");
                check(d.running && !d.oe && !d.hp && !d.lp,"DRYRUN after physical STOP");
                expect("STOP","OK STOP");
                permit=false;
                expect("STATUS",idle);
            } else if(scenario=="--drive-run") {
                next_edge=run_at+25000000;
                until(3180000000ULL);
                check(acks>=315 && d.running && d.oe && d.speed_ok && d.ticks==312500 &&
                      seen_h==7 && seen_l==7 && sectors==0x7e,"sustained run and 800 rpm feedback");
                auto status=request("STATUS");
                check(status.starts_with("STATE=RUN TARGET=800 REF=800 RPM=800 VALID=1 CCR=") &&
                      status.ends_with(" FAULT=0"),"RUN not reached");
                expect("RPM 1200","OK RPM 1200");
                wait_ns(50000000);
                status=request("STATUS");
                unsigned ref=0;
                check(std::sscanf(status.c_str(),"STATE=RAMP TARGET=1200 REF=%u",&ref)==1 &&
                      ref>800 && ref<1200 && status.find(" RPM=800 VALID=1 CCR=")!=std::string::npos &&
                      status.ends_with(" FAULT=0") && d.oe,"retarget failed");
                expect("RPM 0","OK STOP");
                next_edge=0;
                permit=pins_requested=false;
                check(!d.running && !d.oe && !(d.guard_stat&1),"RPM 0 failed to disarm");
                expect("STATUS",idle);
            } else if(scenario=="--drive-stall" || scenario=="--drive-limit") {
                // Isolate slow firmware stops from the independent, latched
                // instantaneous TRIP. Keep a valid sector with no Hall edges.
                const bool limit=scenario=="--drive-limit";
                if(limit) v=2008; // Exactly HOLD on every sample
                const u64 timeout=limit?100000000:250000000;
                const unsigned intervals=limit?10:25;
                until(timeout-2000000);
                check(acks==intervals-1 && d.running && d.oe && d.ccr==(limit?120:360),
                      "unexpected protection timing or CCR");
                while(d.oe) {step(); check(ns<run_at+timeout+2000000,"supervisory protection timeout");}
                std::printf("Supervisory stop +%llu ns after %u intervals\n",ns-run_at,acks);
                pins_requested=false; v=2048;
                wait_ns(1000000); permit=false;
                check(acks==intervals && !d.running && !d.oe && !(d.guard_stat&1) && !trip_at,
                      "incomplete firmware stop or spurious hardware trip");
                expect("STATUS",fault+(limit?"12":"5"));
                expect("START","ERR START");
                expect("STOP","OK STOP");
                expect("STATUS",fault+(limit?"12":"5"));
            } else if(scenario=="--drive-trip") {
                u=2087;
                until(11000000); check(d.ccr==130 && acks==1 && d.oe,"normal duty increment");
                u=2048; v=2008;
                until(15500000); v=2048;
                until(21000000); check(d.ccr==130 && acks==2 && d.oe,"HOLD real path");
                w=2108;
                until(23000000); w=2048;
                until(31000000); check(d.ccr==100 && acks==3 && d.oe,"REDUCE real path");
                until(41000000); check(d.ccr==110 && acks==4 && d.oe,"release real path");
                u=1948; until(41050000);
                check(trip_at && d.fault && !d.running && !d.oe && !d.hp && !d.lp,"ADC did not shut off pads");
                u=2048; permit=pins_requested=false;
                wait_ns(1000000);
                expect("STATUS",fault+"12");
                expect("GUARDSTAT","ARM=0 OK=0 TRIP=1 LEVEL=3 INJECT=0 PEAK=100 PWM=LOCKED");
                std::printf("ADC trip %llu ns, %llu ns after simulated input change\n",trip_at,trip_at-run_at-41000000);
            } else if(scenario=="--drive-watchdog") {
                // Stop the CPU/reader clock. The independent motor clock must inhibit the pads.
                while(d.sys20) step();
                const u64 stop_clock=ns;
                pause_bus=true;
                while(!d.motor_trip) { step(); check(ns-stop_clock<=40000,"motor100 ADC heartbeat watchdog"); }
                check(!d.hp && !d.lp && !d.adc_trip,"motor inhibit before sys20 resume");
                std::printf("Stopped sys20 at %llu ns, motor100 inhibited pads after %llu ns\n",stop_clock,ns-stop_clock);
                wait_ns(10000);
                check(!d.oe && !d.running && d.fault,"watchdog stop retained");
                pause_bus=false;
                permit=pins_requested=false;
                wait_ns(1000000);
                check(d.motor_trip && d.adc_trip && !d.running && !d.hp && !d.lp,"clock resume rejected");
                expect("STATUS",fault+"12");
            } else {
                // Assert fault during the next active high-side pulse, not while blank.
                if(d.hp) while(d.hp) step();
                while(!d.hp) {step(); check(ns<run_at+4000000,"no active high pulse");}
                wait_ns(105);
                check(d.hp && d.lp,"no powered pair before fault");
                if(scenario=="--drive-hall") d.hall_pad=7;
                else if(scenario=="--drive-reset") { d.rst=1; reset_held=true; }
                else d.brk=1;
                const u64 fault_start=ns;
                if(scenario!="--drive-hall") {
                    d.eval();
                    check(!d.hp && !d.lp,"asynchronous pad mask without clock");
                }
                step();
                while(d.hp || d.lp) {step(); check(ns-fault_start<=300,"invalid Hall did not blank");}
                std::printf("Pins blank %llu ns after stimulus (5 ns trace step)\n",ns-fault_start);
                wait_ns(1000000); permit=pins_requested=false;
                check(!d.oe && !d.running && !d.hp && !d.lp,"gate reactivation");
                if(!reset_held) {
                    expect("STATUS",fault+"1");
                    check(d.fault && !(d.guard_stat&1) && !trip_at,"S2 or Hall fault handling");
                    expect("CLEAR","ERR CLEAR");
                    d.brk=0; d.hall_pad=5;
                    wait_ns(2000000);
                    expect("START","ERR START");
                    expect("STATUS",fault+"1");
                }
            }
        } else if (scenario=="--inject") {
            check(request("ADCSTAT").ends_with(" TRIP=0 LIMIT=MON PWM=LOCKED"),"no monitor");
            expect("TRIPTEST","OK TRIPTEST");
            expect("GUARDSTAT","ARM=0 OK=0 TRIP=1 LEVEL=3 INJECT=1 PEAK=0 PWM=LOCKED");
            expect("STATUS",fault+"12");
            check(!run_at && !acks && trip_at && d.fault,"failed live error test");
        } else {
            expect("RPM 800","OK RPM 800");
            expect("DRYRUN","ERR HALL");
            d.hall_pad=5;
            wait_ns(500000);
            permit=true;
            expect("DRYRUN","OK DRYRUN");
            check(run_at && d.running && d.ccr==120 && saw_hi && saw_lo,"internal PWM did not start");
            auto until=[&](u64 dt) {
                check(ns<run_at+dt,"test timing");
                wait_ns(run_at+dt-ns);
            };
            auto verify_ccr=[&](unsigned value, unsigned tick) {
                std::printf("CHECK +%llu ns: ticks=%u CCR=%u running=%u hi=%u lo=%u\n",
                            ns-run_at,acks,d.ccr,d.running,d.hi,d.lo);
                check(d.running && d.ccr==value && d.ccr_v==value && d.ccr_w==value &&
                      acks==tick && !trip_at,"CCR, tick count or trip");
            };
            if (scenario=="--live") {
                u=2087;
                until(11000000); verify_ccr(130,1);
                u=2048; v=2008;
                until(15500000); v=2048;
                until(21000000); verify_ccr(130,2);
                w=2108;
                until(23000000); w=2048;
                until(31000000); verify_ccr(100,3);
                until(41000000); verify_ccr(110,4);
                u=1948;
                until(41050000);
                check(trip_at && d.fault && !d.running && !d.hi && !d.lo,"real ADC guard did not stop core");
                u=2048; permit=false;
                wait_ns(1000000);
                expect("STATUS",fault+"12");
                expect("DRYSTAT","DRY=FAULT TICKS=4 MAX_CCR=130 HOLD=1 REDUCE=1 PWM=LOCKED");
                expect("GUARDSTAT","ARM=0 OK=0 TRIP=1 LEVEL=3 INJECT=0 PEAK=100 PWM=LOCKED");
                std::printf("RUN %llu ns, ADC trip %llu ns (%llu ns after input change)\n",
                            run_at,trip_at,trip_at-run_at-41000000);
            } else if (scenario=="--inject-run") {
                expect("TRIPTEST","OK TRIPTEST");
                permit=false;
                expect("STATUS",fault+"12");
                expect("GUARDSTAT","ARM=0 OK=0 TRIP=1 LEVEL=3 INJECT=1 PEAK=0 PWM=LOCKED");
                expect("DRYSTAT","DRY=FAULT TICKS=0 MAX_CCR=120 HOLD=0 REDUCE=0 PWM=LOCKED");
                check(trip_at>run_at && d.fault && !acks,"live injected BREAK missed");
            } else if (scenario=="--timeout") {
                expect("DRYRUN","ERR DRYRUN");
                expect("GUARD","ERR GUARD");
                expect("START","ERR START");
                until(75000000); verify_ccr(190,7);
                until(82000000);
                check(acks==8 && !d.running && !trip_at && !(d.guard_stat&1),"auto stop");
                permit=false;
                expect("DRYSTAT","DRY=DONE TICKS=8 MAX_CCR=200 HOLD=0 REDUCE=0 PWM=LOCKED");
                expect("STATUS",idle);
                expect("DRYRUN","ERR DRYRUN");
                expect("GUARD","OK GUARD");
                expect("RPM 800","OK RPM 800");
                permit=true;
                expect("DRYRUN","OK DRYRUN");
                check(d.running && d.ccr==120,"new run did not restart");
                expect("STOP","OK STOP");
                permit=false;
                expect("DRYSTAT","DRY=STOP TICKS=0 MAX_CCR=120 HOLD=0 REDUCE=0 PWM=LOCKED");
                expect("STATUS",idle);
                check(!(d.guard_stat&1) && !trip_at,"STOP failed to disarm");
            } else {
                d.hall_pad=4;
                wait_ns(1000000);
                check(d.running && d.hall==4 && d.phase_ok && d.phase==0x13,"Hall IRQ sector");
                d.brk=1;
                wait_ns(1000000);
                permit=false;
                expect("STATUS",fault+"1");
                check(!d.running && !(d.guard_stat&1) && !trip_at && d.fault,"S2 misdiagnosed");
                expect("CLEAR","ERR CLEAR");
            }
        }
        if (trip_at) {
            expect("STOP","OK STOP");
            expect("TESTRESET","OK TESTRESET");
            expect("CLEAR","ERR CLEAR");
            expect("ZERO","ERR ZERO");
            expect("GUARD","ERR GUARD");
            expect("DRYRUN","ERR DRYRUN");
            expect("START","ERR START");
            expect("STATUS",fault+"12");
        }
        if(samples) std::fclose(samples);
        if(driven) std::fclose(driven);
        std::fclose(wave);
        d.final();
        if(drive) std::printf("PASS SoC %s guard, ITCM/UART, %u frame starts, protected pads, seen H=%u L=%u\n",scenario.c_str(),frames,seen_h,seen_l);
        else std::printf("PASS SoC %s guard, ITCM/UART, %u frame starts, six pads low throughout\n",scenario.c_str(),frames);
        return 0;
    }
    expect("ADC","ADC U=0 V=0 W=0 READY=0");
    expect("ZERO","ERR ZERO");
    expect("CURRENT","ERR UNCAL");
    const std::string idle="TEST=IDLE SRC=SYNTH TRIP=0 PWM=LOCKED";
    const std::string held="TEST=PASS SRC=SYNTH TRIP=1 PWM=LOCKED";
    const std::string trace="TEST=PASS SRC=SYNTH SIM_CCR=120,130,130,100,110,0,0 TRIP=1 PWM=LOCKED";
    expect("TESTSTAT",idle);
    expect("SELFTEST 1","ERR CMD");
    if (argc==2 && std::string(argv[1])=="--bad-vector") {
        expect("SELFTEST","ERR SELFTEST HW");
        check(d.test_stat==0xb16f207e && tests_started==1 && tests_tripped==1,
              "wrong measured failure code");
        expect("TESTSTAT","TEST=FAIL SRC=SYNTH TRIP=1 PWM=LOCKED");
        expect("START","ERR START");
        expect("STATUS","STATE=IDLE TARGET=0 REF=0 RPM=0 VALID=0 CCR=0 FAULT=0");
        expect("TESTRESET","OK TESTRESET");
        expect("TESTSTAT",idle);
        std::fclose(wave);
        d.final();
        std::printf("PASS J-DRIVE negative control: HOLD suppressed in temporary RTL copy, error propagated through ITCM/UART, outputs low\n");
        return 0;
    }
    expect("selftest\r",trace); // no motor, Hall=000, no valid physical ADC
    check(d.test_stat==0xb16f247a && tests_started==1 && tests_tripped==1,"missing hardware decisions");
    expect("TESTSTAT",held);
    expect("STATUS","STATE=IDLE TARGET=0 REF=0 RPM=0 VALID=0 CCR=0 FAULT=0");
    expect("START","ERR START");
    expect("STOP","OK STOP");
    expect("TESTSTAT",held);
    expect("SELFTEST","ERR TESTRESET");
    expect("TESTRESET","OK TESTRESET");
    expect("TESTSTAT",idle);
    check(d.test_stat==0xb1600040,"failed shadow reset");
    u=2037;v=2048;w=2059;
    expect("adc","ADC U=2037 V=2048 W=2059 READY=1");
    expect("CURRENT","ERR UNCAL");
    expect("ZERO","OK ZERO PENDING");
    auto status=[&](std::string prefix,std::string peak,std::string ma) {
        auto got=request("ADCSTAT");
        check(got.starts_with(prefix+" SYNC=1 SERR=0 SEQ=") && got.size()+2<=128 && got.ends_with(" PEAK="+peak+" PEAK_MA_NOM="+ma+" TRIP=0 LIMIT=OFF PWM=LOCKED"),"bad ADCSTAT");
    };
    status("READY=1 ZERO=1 BUSY=0 BAD=0 FRAME_ERR=0","0","0.00");
    expect("CURRENT","DELTA U=0 V=0 W=0 UNIT=COUNTS MA_NOM(U,V,W)=0.00,0.00,0.00");
    u=2024;v=2067;w=2056;
    expect("current","DELTA U=-13 V=19 W=-3 UNIT=COUNTS MA_NOM(U,V,W)=-2.09,3.06,-0.48");
    status("READY=1 ZERO=1 BUSY=0 BAD=0 FRAME_ERR=0","19","3.06");
    d.hall_pad=2; // Valid Hall does not arm the diagnostic image
    expect("RPM 800","OK RPM 800");
    expect("SELFTEST","ERR STATE");
    expect("START","ERR START");
    expect("STATUS","STATE=IDLE TARGET=800 REF=0 RPM=0 VALID=0 CCR=0 FAULT=0");
    expect("STOP","OK STOP");
    expect("SELFTEST",trace);  // second pass, this time with a nonzero physical peak
    expect("TESTSTAT",held);
    status("READY=1 ZERO=1 BUSY=0 BAD=0 FRAME_ERR=0","19","3.06");
    expect("CURRENT","DELTA U=-13 V=19 W=-3 UNIT=COUNTS MA_NOM(U,V,W)=-2.09,3.06,-0.48");
    w=0x1800; // Nonzero header in W channel
    status("READY=0 ZERO=0 BUSY=0 BAD=1 FRAME_ERR=1","19","NA");
    expect("CURRENT","ERR UNCAL");
    w=4095;
    expect("ADC","ADC U=2024 V=2067 W=4095 READY=0");
    w=1500;
    expect("ZERO","OK ZERO PENDING");
    status("READY=1 ZERO=0 BUSY=0 BAD=1 FRAME_ERR=0","0","NA");
    w=2047;
    expect("ZERO","OK ZERO PENDING");
    expect("CURRENT","DELTA U=0 V=0 W=0 UNIT=COUNTS MA_NOM(U,V,W)=0.00,0.00,0.00");
    // New zero is 2024/2067/2047. Test signed scaling, fractional zeros
    // and a peak retained across subsequent quiet samples and UART queries.
    u=1000; v=3091; w=2048;
    expect("CURRENT","DELTA U=-1024 V=1024 W=1 UNIT=COUNTS MA_NOM(U,V,W)=-165.00,165.00,0.16");
    u=2024; v=2067; w=2047;
    status("READY=1 ZERO=1 BUSY=0 BAD=0 FRAME_ERR=0","1024","165.00");
    expect("CURRENT","DELTA U=0 V=0 W=0 UNIT=COUNTS MA_NOM(U,V,W)=0.00,0.00,0.00");
    status("READY=1 ZERO=1 BUSY=0 BAD=0 FRAME_ERR=0","1024","165.00");
    d.brk=1;wait_ns(14000000);
    expect("STATUS","STATE=FAULT TARGET=0 REF=0 RPM=0 VALID=0 CCR=0 FAULT=1");
    expect("ZERO","ERR ZERO");
    expect("START","ERR START");
    expect("SELFTEST","ERR STATE");
    d.brk=0;
    expect("TESTSTAT",held);
    expect("TESTRESET","OK TESTRESET");
    expect("TESTSTAT",idle);
    expect("STATUS","STATE=FAULT TARGET=0 REF=0 RPM=0 VALID=0 CCR=0 FAULT=1");
    expect("SELFTEST","ERR STATE");
    check(tests_started==2 && tests_tripped==2,"unexpected autonomous start or missing test trip");
    std::printf("PASS two independent ADC guard tests, measured actions, controller replay, CCR=0, S2 isolation\n");
    check(frames>4000,"missing ADC frames");
    std::fclose(wave);
    d.final();
    std::printf("PASS J-DRIVE-1.8-VERIFY, ITCM/UART, %u sample starts, all six gate outputs low throughout\n",frames);
}
