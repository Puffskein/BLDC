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
    const bool compare=scenario=="--drive-4130" || scenario=="--drive-tuned";
    const bool adjusted=scenario=="--drive-tuned";
    const bool crossover=scenario=="--drive-crossover";
    const bool drive=crossover || compare || scenario=="--drive-stop" || scenario=="--drive-s2" ||
                     scenario=="--drive-trip" || scenario=="--drive-hall" ||
                     scenario=="--drive-reset" || scenario=="--drive-watchdog" ||
                     scenario=="--drive-stall" || scenario=="--drive-limit" || scenario=="--drive-run";
    const bool integration=drive || scenario=="--live" || scenario=="--inject" ||
                           scenario=="--timeout" || scenario=="--s2" || scenario=="--inject-run";
    FILE *samples=scenario=="--live" ? std::fopen("live_samples.txt","w") : nullptr;
    if (scenario=="--live") check(samples!=nullptr,"open live waveform");
    FILE *driven=drive ? std::fopen("drive_samples.txt","w") : nullptr;
    if(drive) check(driven!=nullptr,"open drive waveform");
    std::array<unsigned,29> last_drive{};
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
    // Independent count of completed serial frames. The guard evaluates
    // that conversion on the next bus edge; no register backdoor reads.
    unsigned completed=0, trip_seq=0, disarm_seq=0;
    bool ack_d=false, frame_d=false, armed_d=false;
    // For the trip run, compare UART data to a passive, independent probe
    // of each simulated converter hold and the logic outputs at that time.
    struct Probe { unsigned seq,u,v,w,hall,hp,lp,oe; };
    std::array<Probe,128> around_trip{};
    std::array<uint32_t,11> last{};
    // Optional long simulation. Supply a deterministic train of Hall pin edges,
    // independent of controller outputs, not a mechanical plant model.
    u64 next_edge=0, time_limit=scenario=="--drive-run"?3500000000ULL:
        (compare || scenario=="--drive-trip" || scenario=="--drive-limit"?700000000ULL:
         (!integration?520000000ULL:420000000ULL));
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
            if(bits==3) {
                ++frames; hu=u; hv=v; hw=w;
                if (scenario=="--drive-trip" && (!trip_at || ns-trip_at<=300000)) {
                    unsigned seq=(completed+1)&65535u;
                    around_trip[seq%around_trip.size()]={seq,hu,hv,hw,d.hall,d.hp,d.lp,d.oe};
                }
            }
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
            check((g>>20)==0xa21 && (drive || (g&32)),"wrong guard ID or lock");
            check(!(d.hi&d.lo),"overlapping internal gates");
            if (d.running && !run_at) run_at=ns;
            if (d.adc_frame && !frame_d) completed=(completed+1)&65535u;
            frame_d=d.adc_frame;
            if (armed_d && !(g&1)) disarm_seq=completed;
            armed_d=(g&1)!=0;
            if (d.adc_trip && !trip_at) { trip_at=ns; trip_seq=completed; }
            if (d.adc_trip || d.brk || d.motor_trip)
                check(!d.hi && !d.lo,"BREAK did not inhibit gates in the same simulation sample");
            if (trip_at) check(d.adc_trip,"trip lost");
            if (d.running) check((g&1)!=0,"running without armed guard");
            saw_hi|=(d.hi!=0); saw_lo|=(d.lo!=0);
            if (d.adc_ack && !ack_d) {
                ++acks;
                // Check both severity fields and the peak in the same
                // non-repeating bus read. The dry-run case overrides L1/L2.
                unsigned pk=(g>>8)&4095, base=(g>>3)&3;
                const bool tune=scenario=="--timeout" || crossover;
                unsigned startup=base==3 ? 3 : pk>=(tune?250:240) ? 2 : pk>=((adjusted || tune)?170:160) ? 1 : 0;
                check(d.interval_word==((pk<<16)|(startup<<2)|base),"inconsistent ADC_LIMIT read");
                if(!crossover && tune && acks==1)
                    check(pk==166 && base==1 && startup==0,"startup and running levels not independent");
                std::printf("ACK %llu ns: peak=%u level=%u applied_CCR=%u\n",
                            ns,pk,base,d.ccr);
            }
            ack_d=d.adc_ack;
            if (driven) {
                std::array<unsigned,29> row={u,v,w,d.adc_frame,g&1,(g>>8)&4095,(g>>3)&3,d.adc_ack,
                    d.adc_trip,d.motor_trip,d.fault,d.running,d.ccr,d.hi,d.lo,d.oe,d.hp,d.lp,
                    d.hall_pad,d.hall,d.phase_ok,d.phase,d.brk,d.rst,(g>>5)&1,unsigned(pause_bus),
                    d.startup_level,d.tune_hold,d.tune_reduce};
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
        u64 end=ns+(cmd=="HELP"?28000000:20000000); // 2.1 extends the HELP line
        while(uart.answers==before) {step(); check(ns<end,"no response");}
        wait_ns(12000);
        return uart.last;
    };
    auto expect = [&](std::string cmd, std::string result) {
        check(request(cmd)==result,("wrong response to "+cmd+", expected "+result).c_str());
    };
    auto limits = [&](unsigned one, unsigned two) {
        const std::string prefix="L1="+std::to_string(one)+" L2="+std::to_string(two)+" L3=600";
        expect("LIMITSTAT",prefix+" RUN=160,240,600");
    };
    auto check_history = [&](unsigned peak_seq=0) {
        const bool limited=scenario=="--drive-limit";
        auto read_words=[&](std::string s, std::string prefix) {
            check(s.starts_with(prefix) && s.size()==prefix.size()+35,"HISTORY record length or address");
            std::array<unsigned,4> a{};
            unsigned n=unsigned(prefix.size());
            for(unsigned k=0;k<4;++k) {
                if(k) check(s[n++]==',',"HISTORY separator");
                for(unsigned j=0;j<8;++j) {
                    char c=s[n++];
                    check((c>='0' && c<='9') || (c>='A' && c<='F'),"HISTORY hex digit");
                    a[k]=(a[k]<<4) | (c>='A'?c-'A'+10:c-'0');
                }
            }
            return a;
        };
        auto hdr=read_words(request("history"),"HISTORY=");
        check(hdr[2]==(limited?0x00806806u:0x00800800u) && hdr[3]==(limited?2055u:2048u),
              "HISTORY lost offset snapshot");
        for(unsigned bank=0;bank<2;++bank) {
            unsigned h=hdr[bank], head=(h>>19)&31, mark=(h>>14)&31;
            check((h>>24)==0x60,"HISTORY expected frozen, triggered bank with 32 frames");
            unsigned prev=0, slots=0;
            bool high_seen=false;
            for(unsigned n=0;n<32;++n) {
                unsigned index=(head+n)&31;
                char prefix[8];
                std::snprintf(prefix,sizeof(prefix),"H%02X=",bank*32+index);
                auto a=read_words(request(""),prefix);
                unsigned seq=((a[2]>>20) | (a[3]<<12))&65535u;
                if(limited) {
                    const unsigned frame=(a[3]>>24)&1, ccr=(a[3]>>4)&2047;
                    const unsigned ru=(a[1]>>16)&4095, rv=((a[1]>>28)|(a[2]<<4))&4095, rw=(a[2]>>8)&4095;
                    check((index==mark)==(n==23) && !(h&(1u<<13)),"HISTORY wrong limit trigger position or truncated tail");
                    check(!(a[3] & ((511u<<15)|(1u<<25))),"HISTORY unexpected mask or post-TRIP sample");
                    check(!n || seq==((prev+frame)&65535u),"HISTORY limit sequence gap");
                    prev=seq;
                    if(!bank) {
                        check(frame && ccr==120 && (a[3]>>31) && (a[3]&(1u<<26)),
                              "HISTORY missing driven sample at first crossing");
                        check(n<23 ? (ru==2054 && rv==2054 && rw==2055) :
                                     (ru==1583 && rv==2306 && rw==2267),
                              "HISTORY wrong ADC data around first 471-count crossing");
                        if(index==mark) check(seq==peak_seq,"HISTORY first crossing disagrees with TRACEPEAK");
                    } else {
                        // Disarm may coincide with a conversion. Otherwise its
                        // synthetic marker has no new sequence or stale inputs.
                        check(ccr==0 && (frame || index==mark),"HISTORY wrong CCR or missing frame near stop");
                        if(index==mark) {
                            check(seq==disarm_seq || ((seq+1)&65535u)==disarm_seq,
                                  "HISTORY B marker not aligned with GUARD disarm");
                            if(!frame) check(!ru && !rv && !rw && !a[0] && !(a[1]&65535u),
                                             "HISTORY frameless disarm reused ADC or gate data");
                        }
                        if(n<21) check(ru==1584 && rv==2306 && rw==2267,"HISTORY lost sustained limit");
                        if(n>24) check(ru==2048 && rv==2048 && rw==2048 && !(a[3]&(1u<<26)) &&
                                       !(a[0]&(127u<<20)),"HISTORY missing quiet samples after disarm");
                    }
                    continue;
                }
                check(!n || seq==((prev+1)&65535u),"HISTORY sequence gap");
                prev=seq;
                const auto &p=around_trip[seq%around_trip.size()];
                check(p.seq==seq && ((a[1]>>16)&4095)==p.u &&
                      (((a[1]>>28)|(a[2]<<4))&4095)==p.v && ((a[2]>>8)&4095)==p.w,
                      "HISTORY ADC data do not match serial model");
                check((a[1]&(1u<<13)) && ((a[0]>>16)&7)==p.hall &&
                      ((a[0]>>20)&7)==p.hp && ((a[0]>>23)&7)==p.lp && ((a[0]>>26)&1)==p.oe,
                      "HISTORY stale or misaligned Hall, permit or gate bits");
                if(p.oe) {
                    unsigned elapsed=((a[0]>>28)|(a[1]<<4))&16383, slot=(a[1]>>10)&7;
                    check(slot<5 && slot==elapsed/2000 && elapsed%2000>=115 && elapsed%2000<=143,
                          "HISTORY wrong carrier position");
                    slots|=1u<<slot;
                    high_seen|=p.hp!=0;
                }
                if(index==mark) {
                    check(p.u==(bank?1448u:1449u) && p.oe && p.hall==5 &&
                          ((a[3]>>4)&2047)==110 && ((a[3]>>15)&511)==bank &&
                          (!bank || seq==trip_seq),"HISTORY wrong trigger or CCR");
                }
            }
            if(!limited) check(high_seen && slots==31,"HISTORY missing ON window or slots");
        }
        expect("","END HISTORY");
        if(limited) {
            check(!trip_at && !d.adc_trip && !d.oe && !(d.guard_stat&1),"hardware trip or restart during limit history");
            std::printf("PASS UART HISTORY: first 471-count crossing, sustained 470, software disarm without TRIP, 64 rows\n");
        } else std::printf("PASS UART HISTORY: 64 chronological rows, Hall, six gates, permit, 5 slots, ADC and triggers\n");
    };
    expect("","READY");
    expect("version","FW=J-DRIVE-2.1-TUNE BOARD=19 PWM=GUARDED PP=4 CAL=NO DT=100 LIM=160,240,600");
    expect("STATUS","STATE=IDLE TARGET=0 REF=0 RPM=0 VALID=0 CCR=0 FAULT=0");
    if (integration) {
        const std::string idle="STATE=IDLE TARGET=0 REF=0 RPM=0 VALID=0 CCR=0 FAULT=0";
        const std::string fault="STATE=FAULT TARGET=0 REF=0 RPM=0 VALID=0 CCR=0 FAULT=";
        expect("GUARD","ERR GUARD");
        if(drive) expect("START","ERR START");
        expect("TRIPTEST","ERR TRIPTEST");
        expect("DRYRUN","ERR DRYRUN");
        // Reproduce captured raw words and offsets for the first limited
        // interval. Later samples are deliberately synthetic, not a plant.
        if (adjusted || crossover) expect("LIMIT1 170","OK LIMIT1");
        if (crossover) expect("LIMIT2 250","OK LIMIT2");
        if (compare || scenario=="--drive-limit") {u=2054; v=2054; w=2055;}
        else u=v=w=2048;
        if (scenario=="--timeout") {
            expect("limit1 170","OK LIMIT1");
            expect("LIMIT2 250","OK LIMIT2");
            limits(170,250);
        }
        expect("ZERO","OK ZERO PENDING");
        wait_ns(1600000);
        if (scenario=="--inject-run") {
            v=1888;
            wait_ns(100000);
            v=2048;
            expect("GUARD","ERR GUARD"); // unconsumed HOLD peak must block arm
            expect("GUARDSTAT","ARM=0 OK=0 TRIP=0 LEVEL=1 INJECT=0 PEAK=160 PWM=LOCKED");
            expect("ZERO","OK ZERO PENDING");
            wait_ns(1600000);
        }
        expect("GUARD","OK GUARD");
        expect("GUARDSTAT","ARM=1 OK=1 TRIP=0 LEVEL=0 INJECT=0 PEAK=0 PWM=LOCKED");
        if (scenario=="--timeout") {
            expect("LIMIT1 180","ERR STATE");
            expect("LIMIT2 260","ERR STATE");
            expect("LIMITRESET","ERR STATE");
            limits(170,250);
        }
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
                expect("TRACEPEAK","ERR STATE");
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
                expect("LIMIT1 180","ERR STATE");
                expect("STARTLOG","ERR STATE");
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
                auto summary=request("STARTSTAT");
                unsigned logged=0, first_us=0, first_ccr=0;
                check(std::sscanf(summary.c_str(),
                      "MODE=REAL N=%u FAULT=0 H0=5 H1=4 FIRST_US=%u FIRST_CCR=%u",
                      &logged,&first_us,&first_ccr)==3 && logged>=5 &&
                      first_us>=24900 && first_us<=25500 && first_ccr==140,
                      "first physical Hall edge time, sector or acknowledged CCR lost");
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
                auto ending=request("STARTSTAT");
                check(ending.starts_with("MODE=REAL N=") &&
                      ending.find(" FAULT=0 H0=5 H1=4 ")!=std::string::npos &&
                      ending.find(" TARGET=800 RAMP_T=")!=std::string::npos &&
                      ending.find(" RUN=1 FULL=0 ")!=std::string::npos,
                      "first stable RUN not retained after retarget and stop");
            } else if (crossover) {
                // Same peak at the handover. Only the selected policy changes.
                u=2215;
                for(unsigned i=0;i<5;i++) {
                    until(25000000ULL+i*10000000ULL);
                    d.hall_pad=std::array<unsigned,5>{4,6,2,3,1}[i];
                }
                check(acks==6 && d.ccr==160 && d.speed_ok,"unexpected handover CCR");
                u=2288;
                until(74000000);
                check(acks==7 && d.ccr==130,"fixed PI REDUCE must override startup HOLD");
                u=2648;
                until(75000000);
                check(d.adc_trip && !d.oe && !d.hp && !d.lp,"hard trip missed after tuning");
                permit=pins_requested=false;
                expect("STATUS",fault+"12");
                auto summary=request("STARTSTAT");
                check(summary.starts_with("MODE=REAL N=7 FAULT=12 H0=5 H1=4 ") &&
                      summary.ends_with(" TARGET=800 RAMP_T=5 RUN=0 FULL=0 L1=170 L2=250 L3=600"),"crossover summary");
                expect("STARTPEAK","PEAK=167 T=1 UNIT=COUNTS");
                check(request("TRACE").find(" CAUSE=OVER ")!=std::string::npos,"missing trip trace");
                expect("STARTLOG","STARTLOG N=7");
                for(unsigned i=1;i<=7;i++){
                    unsigned prior=i<=5?110+10*i:160;
                    auto prefix="T="+std::to_string(i)+" CCR="+std::to_string(prior)+" NEXT="+
                        std::to_string(i<=4?prior+10:i<=6?160:130)+" PK="+std::to_string(i<=6?167:240)+
                        " LV="+std::to_string(i<=5?0:i-5)+" CNT="+std::to_string(i<=5?0:i-5);
                    auto line=request("");
                    check(line.starts_with(prefix+" H=") && line.ends_with(i<=5?" S=2":" S=3"),"wrong crossover control row");
                }
                expect("","END STARTLOG");
                std::puts("PASS startup to fixed PI crossover at same measured peak, later 600-count trip");
            } else if(compare) {
                // Same synthesized current input, no mechanical plant. Only the
                // amplitudes at the two ends are taken from the 4130 capture.
                // Intervening intervals and pulse timing are assumptions.
                u=1593;v=2253;w=2308;
                until(3000000);
                u=2054;v=2054;w=2055;
                until(105000000);
                check(d.running && acks==10 && d.ccr==180,"initial 120->90 recovery");
                // Narrow repeated peak, one sample per PWM period, quieter tails.
                for(unsigned k=0;k<960;k++) {
                    u=1887; v=2212; w=2060;
                    wait_ns(20000);
                    u=2054; v=2054; w=2055;
                    wait_ns(80000);
                }
                check(!d.adc_trip && acks==20,"unexpected TRIP or interval count");
                if(adjusted) {
                    check(d.running && d.oe && d.ccr==280,"tuned startup did not advance");
                    expect("STOP","OK STOP");
                } else {
                    check(!d.running && !d.oe && !(d.guard_stat&1),"missing 10-interval HOLD stop");
                    expect("STATUS",fault+"12");
                }
                permit=pins_requested=false;
                check(!d.hp && !d.lp && !d.oe,"stop did not blank outputs");
                expect("TRACE","TRACE=NONE");
                auto sum=request("STARTSTAT");
                check(sum.starts_with(adjusted?"MODE=REAL N=20 FAULT=0 H0=5 H1=0":"MODE=REAL N=20 FAULT=12 H0=5 H1=0"),"20 tick summary");
                expect("STARTPEAK","PEAK=461 T=1 UNIT=COUNTS");
                expect("STARTLOG","STARTLOG N=20");
                for(unsigned k=1;k<=20;k++){
                    unsigned prior=k==1?120:k<=10||adjusted?70+10*k:180;
                    unsigned next=k<=10||adjusted?80+10*k:k==20?0:180;
                    unsigned lvl=k==1?2:k<=10||adjusted?0:1;
                    unsigned pk=k==1?461:k<=10?0:167;
                    std::string row="T="+std::to_string(k)+" CCR="+std::to_string(prior)+
                        " NEXT="+std::to_string(next)+" PK="+std::to_string(pk)+
                        " LV="+std::to_string(lvl)+" CNT="+std::to_string(k==1?1:lvl?k-10:0)+
                        " H=5 RPM=0 S=2";
                    expect("",row);
                }
                expect("","END STARTLOG");
                std::printf("PASS synthetic 4130 replay, no Hall movement, adjusted=%d, 20 verified ticks\n",int(adjusted));
            } else if(scenario=="--drive-stall" || scenario=="--drive-limit") {
                // Isolate slow firmware stops from the independent, latched
                // instantaneous TRIP. Keep a valid sector with no Hall edges.
                const bool limit=scenario=="--drive-limit";
                // Exercise the software fault even when no single conversion
                // reaches TRIP. Only the first millisecond has the largest peak.
                if(limit) {
                    u=1583; v=2306; w=2267;
                    wait_ns(1000000);
                    check(!trip_at && ((d.guard_stat>>3)&3)==2 && ((d.guard_stat>>8)&4095)==471,
                          "board sample must reduce without hardware trip");
                    u=1584;
                }
                const u64 timeout=limit?100000000:250000000;
                const unsigned intervals=limit?10:25;
                until(timeout-2000000);
                check(acks==intervals-1 && d.running && d.oe && d.ccr==(limit?0:360),
                      "unexpected protection timing or CCR");
                while(d.oe) {step(); check(ns<run_at+timeout+2000000,"supervisory protection timeout");}
                std::printf("Supervisory stop +%llu ns after %u intervals\n",ns-run_at,acks);
                pins_requested=false; u=v=w=2048;
                wait_ns(1000000); permit=false;
                check(acks==intervals && !d.running && !d.oe && !(d.guard_stat&1) && !trip_at,
                      "incomplete firmware stop or spurious hardware trip");
                expect("STATUS",fault+(limit?"12":"5"));
                expect("START","ERR START");
                expect("STOP","OK STOP");
                expect("STATUS",fault+(limit?"12":"5"));
                if(limit) {
                    expect("TRACE","TRACE=NONE");
                    expect("TRACEBAD","TRACEBAD=NONE");
                    auto peak=request("tracepeak");
                    check(peak.starts_with("TRACEPEAK=MAX SEQ=") &&
                        peak.ends_with(" CAUSE=VALID MASK=0 FRAME=1 DRIVE=1 SYNC=1 CCR=120 PEND=0"
                                       " RAW=1583,2306,2267 ZERO=2054,2054,2055 DELTA=-471,252,212"),
                        "471-count peak lost on interval ACKs, software stop or UART STOP");
                    // End the original waveform at TRACEPEAK. Read the much
                    // longer stopped-state UART transcript only afterwards.
                    std::fclose(driven); driven=nullptr;
                    unsigned peak_seq=0;
                    check(std::sscanf(peak.c_str(),"TRACEPEAK=MAX SEQ=%u",&peak_seq)==1,"missing limit peak sequence");
                    check_history(peak_seq);
                    check(request("STARTSTAT").starts_with("MODE=REAL N=10 FAULT=12 H0=5 H1=0 FIRST_US=0 FIRST_CCR=0"),
                          "missing 10-tick software-limit stop");
                    expect("STARTPEAK","PEAK=471 T=1 UNIT=COUNTS");
                    expect("LIMITLOG","LIMITLOG N=10");
                    for(unsigned i=1; i<=10; ++i) {
                        const unsigned prior=i<=4?150-30*i:0, next=i<=3?120-30*i:0;
                        const std::string prefix="T="+std::to_string(i)+" CCR="+std::to_string(prior)+
                            " NEXT="+std::to_string(next)+" PK="+(i==1?"471":"470")+" LV=2 CNT="+
                            std::to_string(i)+" H=5 RPM=0 S=2";
                        expect("",prefix);
                    }
                    expect("","END LIMITLOG");
                    expect("LIMIT2 250","ERR STATE");
                    std::puts("PASS LIMITLOG 10 consecutive reductions, fault and first interval preserved");
                }
            } else if(scenario=="--drive-trip") {
                expect("HISTORY","ERR STATE");
                u=2207;
                until(11000000); check(d.ccr==130 && acks==1 && d.oe,"normal duty increment");
                u=2048; v=1888;
                until(15500000); v=2048;
                until(21000000); check(d.ccr==130 && acks==2 && d.oe,"HOLD real path");
                w=2288;
                until(23000000); w=2048;
                until(31000000); check(d.ccr==100 && acks==3 && d.oe,"REDUCE real path");
                until(40700000); check(d.ccr==110 && acks==4 && d.oe,"release real path");
                // Trigger A at 599, preserve a separate B trigger at 600.
                u=1449; until(40750000);
                check(!d.adc_trip && ((d.guard_stat>>3)&3)==2 && d.oe,"599 must REDUCE");
                u=2048; until(41000000);
                u=1448; v=2270; w=2061; until(41050000);
                check(trip_at && d.fault && !d.running && !d.oe && !d.hp && !d.lp,"ADC did not shut off pads");
                u=v=w=2048; permit=pins_requested=false;
                wait_ns(1000000);
                expect("STATUS",fault+"12");
                expect("GUARDSTAT","ARM=0 OK=0 TRIP=1 LEVEL=3 INJECT=0 PEAK=600 PWM=LOCKED");
                expect("TRACEBAD","TRACEBAD=NONE");
                // Even though the live guard sees a larger sample after it
                // trips and later loses ZERO, both trigger records must hold.
                u=2800; wait_ns(100000);
                u=2050; v=1900; w=4095; wait_ns(100000);
                u=v=w=2048; wait_ns(100000);
                check(request("ADCSTAT").starts_with("READY=1 ZERO=0 BUSY=0 BAD=1 FRAME_ERR=0 SYNC=1 SERR=0"),
                      "missing post-trip zero invalidation");
                const std::string trigger=std::to_string(trip_seq)+
                    " CAUSE=OVER MASK=1 FRAME=1 DRIVE=1 SYNC=1 CCR=110 PEND=0"
                    " RAW=1448,2270,2061 ZERO=2048,2048,2048 DELTA=-600,222,13";
                expect("trace","TRACE=TRIP SEQ="+trigger);
                expect("TRACEPEAK","TRACEPEAK=MAX SEQ="+trigger);
                auto bad=request("TRACEBAD");
                check(bad.starts_with("TRACEBAD=BAD SEQ=") &&
                      bad.find(" CAUSE=RAIL MASK=4 FRAME=1 DRIVE=0 SYNC=0 ")!=std::string::npos &&
                      bad.ends_with(" RAW=2050,1900,4095 ZERO=2048,2048,2048 DELTA=NA POST=1"),
                      "missing first invalid frame after disarm");
                expect("STOP","OK STOP");
                expect("TRACE","TRACE=TRIP SEQ="+trigger);
                expect("TRACEBAD",bad);
                check_history();
                expect("STATUS",fault+"12");
                check(request("STARTSTAT").starts_with("MODE=REAL N=4 FAULT=12 H0=5 H1=0 FIRST_US=0 FIRST_CCR=0"),
                      "partial last interval mistaken for completed tick");
                expect("STARTPEAK","PEAK=600 T=5 UNIT=COUNTS");
                expect("LIMITRESET","ERR STATE");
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
            auto injected=request("TRACE");
            check(injected.starts_with("TRACE=TRIP SEQ=") &&
                  injected.find(" CAUSE=INJECT MASK=64 ")!=std::string::npos &&
                  injected.ends_with(" ZERO=2048,2048,2048 DELTA=NA"),"digital fault mislabeled as measured current");
            expect("TRACEBAD","TRACEBAD=BAD"+injected.substr(std::strlen("TRACE=TRIP"))+" POST=0");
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
                u=2207;
                until(11000000); verify_ccr(130,1);
                u=2048; v=1888;
                until(15500000); v=2048;
                until(21000000); verify_ccr(130,2);
                w=2288;
                until(23000000); w=2048;
                until(31000000); verify_ccr(100,3);
                until(41000000); verify_ccr(110,4);
                u=1448;
                until(41050000);
                check(trip_at && d.fault && !d.running && !d.hi && !d.lo,"real ADC guard did not stop core");
                u=2048; permit=false;
                wait_ns(1000000);
                expect("STATUS",fault+"12");
                expect("DRYSTAT","DRY=FAULT TICKS=4 MAX_CCR=130 HOLD=1 REDUCE=1 PWM=LOCKED");
                expect("GUARDSTAT","ARM=0 OK=0 TRIP=1 LEVEL=3 INJECT=0 PEAK=600 PWM=LOCKED");
                expect("TRACE","TRACE=TRIP SEQ="+std::to_string(trip_seq)+
                       " CAUSE=OVER MASK=1 FRAME=1 DRIVE=0 SYNC=0 CCR=110 PEND=0"
                       " RAW=1448,2048,2048 ZERO=2048,2048,2048 DELTA=-600,0,0");
                expect("TRACEBAD","TRACEBAD=NONE");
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
                // The original 160-count hold would prevent the first +10
                // step. Actual sampling, tuning and internal PWM run while
                // all six gate pads remain disabled.
                u=2214;
                until(4000000); u=2048;
                expect("DRYRUN","ERR DRYRUN");
                expect("GUARD","ERR GUARD");
                expect("START","ERR START");
                until(75000000); verify_ccr(190,7);
                until(82000000);
                check(acks==8 && !d.running && !trip_at && !(d.guard_stat&1),"auto stop");
                permit=false;
                expect("DRYSTAT","DRY=DONE TICKS=8 MAX_CCR=200 HOLD=0 REDUCE=0 PWM=LOCKED");
                expect("STATUS",idle);
                auto dry_summary=request("STARTSTAT");
                check(dry_summary.starts_with("MODE=DRY N=8 FAULT=0 H0=5 H1=0 FIRST_US=0 FIRST_CCR=0 ") &&
                      dry_summary.ends_with(" TARGET=800 RAMP_T=0 RUN=0 FULL=0 L1=170 L2=250 L3=600"),
                      "missing dry-run summary or saved limits");
                expect("STARTPEAK","PEAK=166 T=1 UNIT=COUNTS");
                expect("STARTLOG","STARTLOG N=8");
                for (unsigned i=1;i<=8;++i) {
                    auto s="T="+std::to_string(i)+" CCR="+std::to_string(110+10*i)+
                           " NEXT="+std::to_string(120+10*i)+" PK="+(i==1?"166":"0")+
                           " LV=0 CNT=0 H=5 RPM=0 S=2";
                    expect("",s);
                }
                expect("","END STARTLOG");
                expect("LIMITLOG","LIMITLOG N=8");
                expect("","END LIMITLOG");
                std::puts("PASS tuned dry-run, 166 counts under L1=170 vs fixed HOLD at 160, 8 intervals");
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
                // A separate short, locked run distinguishes L2=250 HOLD
                // from the default 240 REDUCE, without changing the original
                // 8-tick timeout or the stop-before-tick-one assertions.
                limits(170,250);
                expect("GUARD","OK GUARD");
                expect("RPM 800","OK RPM 800");
                permit=true;
                expect("DRYRUN","OK DRYRUN");
                check(d.running && !d.oe && acks==8,"tuned DRYRUN did not start");
                w=2288; wait_ns(2000000); w=2048;
                wait_ns(9000000);
                verify_ccr(120,9);
                expect("STOP","OK STOP");
                permit=false;
                expect("DRYSTAT","DRY=STOP TICKS=1 MAX_CCR=120 HOLD=1 REDUCE=0 PWM=LOCKED");
                expect("LIMITRESET","OK LIMITRESET");
                limits(160,240);
                std::puts("PASS tuned DRYRUN 240 HOLD vs fixed REDUCE, STOP locked");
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
    expect("HELP","VERSION ADC ADCSTAT ZERO CURRENT HALL PI STATUS HELP RPM STOP CLEAR SELFTEST TESTSTAT TESTRESET GUARD GUARDSTAT DRYRUN DRYSTAT TRIPTEST TRACE TRACEBAD TRACEPEAK START HISTORY LIMITSTAT LIMIT1 LIMIT2 LIMITRESET STARTSTAT STARTPEAK STARTLOG LIMITLOG");
    if(scenario.empty()) {
        for (auto cmd: {"STARTSTAT","STARTLOG","STARTPEAK","LIMITLOG"})
            expect(cmd,"ERR EMPTY");
        limits(160,240);
        for (auto cmd: {"LIMIT1","LIMIT2 -1","LIMIT1 5x","LIMITSTAT 0","LIMITRESET 1","LIMIT3 700"})
            expect(cmd,"ERR CMD");
        for (auto cmd: {"LIMIT1 0","LIMIT1 240","LIMIT2 160","LIMIT2 400","LIMIT2 65536"})
            expect(cmd,"ERR RANGE");
        limits(160,240);
        expect("limit1 239","OK LIMIT1");
        expect("LIMIT2 239","ERR RANGE");
        expect("LIMIT2 399","OK LIMIT2");
        limits(239,399);
        expect("LIMIT1 1","OK LIMIT1");
        expect("LIMIT2 2","OK LIMIT2");
        expect("LIMIT1 2","ERR RANGE");
        limits(1,2);
        expect("LIMITRESET","OK LIMITRESET");
        limits(160,240);
        std::puts("PASS tuning parser, hardware bounds, ordering and reset");
    }
    expect("TRACE","TRACE=NONE");
    expect("TRACEBAD","TRACEBAD=NONE");
    expect("TRACEPEAK","TRACEPEAK=NONE");
    expect("TRACE 0","ERR CMD");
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
    std::printf("PASS J-DRIVE-2.1-TUNE, ITCM/UART, %u sample starts, all six gate outputs low throughout\n",frames);
}
