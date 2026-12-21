`timescale 1ns/1ps
// Public-port model only: use elapsed carrier time and request ages, never
// the DUT's counter internals, accumulator, deadtime targets or hierarchy.
module tb_pwm_input_matrix;
    localparam CLOCK=0, RESET=1, START=2, STOP=3, BRAKE=4, CLEAR=5, VALID=6,
               RATE=7, ALIGN=8, U=9, V=10, W=11, DEAD=12, SYNC=13, PHASE=14, N=15;
    reg clk=0, rst_n=1, start=0, stop=0, brk=0, clr=0, valid=0, rect=1;
    reg [12:0] k;
    reg [1:0] mode;
    reg [16:0] u,v,w;
    reg [11:0] dead;
    reg [5:0] phase;
    wire running,trip,ready,applied,rejected,period_evt,down,step,released_hw;
    wire [15:0] count;
    wire [2:0] raw,hi,lo;
    bldc_pwm_10khz dut (
        .clk_motor_i(clk),.rst_motor_ni(rst_n),.start_i(start),.stop_i(stop),
        .break_async_i(brk),.clear_trip_i(clr),.cfg_valid_i(valid),.rate_code_i(k),
        .align_i(mode),.ccr_u_i(u),.ccr_v_i(v),.ccr_w_i(w),.dead_ticks_i(dead),
        .sync_rect_i(rect),.phase_cmd_i(phase),.cfg_ready_o(ready),
        .cfg_applied_o(applied),.cfg_rejected_o(rejected),.running_o(running),
        .trip_o(trip),.period_evt_o(period_evt),.count_o(count),.count_down_o(down),
        .count_step_o(step),.pwm_raw_o(raw),.hi_drive_o(hi),.lo_drive_o(lo),
        .release_done_o(released_hw)
    );

    integer age[0:2], ccr[0:2], rate, align_active, dt, t, released;
    reg on_q, armed, setup_ok, last_start, last_clear, complement;
    integer i,j,scenario,checks=0,pairs=0,diagonal=0,orders=0,ctrl=0;
    integer commits=0, rejects=0, frames=0;
    integer adjacent_accept=0, adjacent_reject=0, adjacent_blocked=0;
    reg [N-1:0] bits;
    function automatic integer slot(input integer tick_index);
        slot = tick_index * rate / 5000;
    endfunction
    function automatic bit compare_at(input integer tick_index, threshold);
        integer s;
        begin
            s=slot(tick_index);
            case(align_active)
                0: compare_at=s<threshold;
                1: compare_at=s>=2*rate-threshold;
                default: compare_at=s<threshold || s>=2*rate-threshold;
            endcase
        end
    endfunction
    task automatic checked_tick;
        integer p,limit,s,target;
        reg prior_run, can_take, ok, accept, reject_now, end_now, high;
        reg [2:0] expect_hi,expect_lo,expect_raw;
        begin
            #4;
            if (!rst_n || brk) begin
                on_q=0; armed=0; released=0; last_start=1;
            end
            if (!rst_n) begin
                setup_ok=0; last_clear=1; rate=5000; align_active=0; dt=0;
                complement=0; t=0;
                for (p=0;p<3;p=p+1) ccr[p]=0;
            end
            prior_run=on_q && !stop;
            end_now=prior_run && t==9999;
            can_take=released==2 && (!prior_run || end_now);
            if (ready!==can_take || running!==prior_run || trip!==!armed || released_hw!==(released==2))
                $fatal(1,"pre-edge control i=%0d j=%0d context=%0d t=%0d",i,j,scenario,t);
            if (!prior_run && {hi,lo}!==0) $fatal(1,"not inhibited before edge");
            if (step!==(prior_run && slot(t+1)!=slot(t))) $fatal(1,"wrong clock enable");
            limit=(mode==2)?k:2*k;
            ok=armed && !stop && k>=2500 && k<=5000 && mode<3 &&
               u<=limit && v<=limit && w<=limit &&
               (!on_q || (mode==align_active && dead==dt && rect==complement));
            accept=can_take && valid && ok;
            reject_now=can_take && valid && !ok;
            if (scenario==4 && order_pulse && valid) begin
                if (accept) adjacent_accept=adjacent_accept+1;
                else if (reject_now) adjacent_reject=adjacent_reject+1;
                else adjacent_blocked=adjacent_blocked+1;
            end

            // At E the leg consumes the pre-E comparator and the live action.
            // Signed age is positive for high and negative for low.
            for (p=0;p<3;p=p+1) begin
                high=compare_at(t,ccr[p]);
                case (phase[2*p+:2])
                    0: target=0;
                    1: target=high?1:(complement?-1:0);
                    2: target=1;
                    3: target=-1;
                endcase
                if (!prior_run || target==0) age[p]=0;
                else if (target*age[p]<=0) age[p]=target;
                else age[p]=age[p]+target;
                expect_hi[p]=age[p]>dt;
                expect_lo[p]=age[p]<-dt;
            end
            if (accept) begin
                setup_ok=1; rate=k; align_active=mode; dt=dead; complement=rect;
                ccr[0]=u; ccr[1]=v; ccr[2]=w; commits=commits+1;
            end
            if (reject_now) rejects=rejects+1;
            if (end_now) frames=frames+1;
            t=(!prior_run || end_now)?0:t+1;
            if (released==2) begin
                if (stop) on_q=0;
                else if (armed && !last_start && start && setup_ok && !reject_now) on_q=1;
                if (!on_q && !prior_run && clr && !last_clear && !start) armed=1;
                last_start=start;
            end else if (rst_n && !brk) released=released+1;
            last_clear=clr || !rst_n;
            #1; clk=1; #1;
            if ({applied,rejected,period_evt,running,trip}!=={accept,reject_now,end_now,on_q,!armed})
                $fatal(1,"result i=%0d j=%0d context=%0d t=%0d got=%b exp=%b",i,j,scenario,t,
                       {applied,rejected,period_evt,running,trip},{accept,reject_now,end_now,on_q,!armed});
            s=slot(t);
            if (count!==(align_active==0?s:(align_active==1?2*rate-1-s:(s<rate?s:2*rate-s))) ||
                down!==(align_active==1 || (align_active==2 && s>=rate))) $fatal(1,"counter/dir");
            for (p=0;p<3;p=p+1) expect_raw[p]=compare_at(t,ccr[p]);
            if (raw!==expect_raw || hi!==expect_hi || lo!==expect_lo || (hi&lo)!==0)
                $fatal(1,"gates i=%0d j=%0d context=%0d t=%0d got=%b expected=%b",i,j,scenario,t,
                       {raw,hi,lo},{expect_raw,expect_hi,expect_lo});
            checks=checks+1;
            #4; clk=0;
        end
    endtask
    task automatic drive(input [N-1:0] b, input bit submit_fields);
        begin
            rst_n=!b[RESET]; start=b[START]; stop=b[STOP]; brk=b[BRAKE]; clr=b[CLEAR];
            valid=b[VALID] || (submit_fields && |b[SYNC:RATE]);
            k=b[RATE]?3750:5000; mode=b[ALIGN]?2:0;
            u=b[U]?8000:1000; v=b[V]?101:2000; w=b[W]?1234:3000;
            dead=b[DEAD]?3:1; rect=!b[SYNC]; phase=b[PHASE]?6'b10_00_11:6'b01_01_01;
            if (b[CLOCK]) begin
                // A clock pair means a real pause before sampling the peer.
                // STOP masks outputs, while reset and Break also latch.
                #31;
                if ((!rst_n || brk || stop) && {hi,lo}!==0) $fatal(1,"clock pause kill");
                if ((!rst_n || brk) && trip!==1) $fatal(1,"clock pause trip");
                if (rst_n && !brk && !stop && running!==on_q) $fatal(1,"clock pause changed run");
            end
        end
    endtask
    task automatic prepare(input integer state_id);
        integer p;
        begin
            drive(1<<RESET,0); checked_tick(); drive(0,0); repeat(2) checked_tick();
            if (state_id!=3) begin
                clr=1; checked_tick(); clr=0; valid=1; checked_tick(); valid=0;
                if (state_id==1 || state_id==2) begin
                    start=1; checked_tick(); start=0;
                    if (state_id==2) begin
                        // Clock the real DUT to the last slot. Skip model work
                        // only during this fixed, undisturbed warm-up interval.
                        repeat(9996) begin #5; clk=1; #5; clk=0; end
                        t=9996; last_start=0;
                        for (p=0;p<3;p=p+1) age[p]=ccr[p]-t;
                        repeat(3) checked_tick();
                    end else repeat(7) checked_tick();
                end
            end
        end
    endtask
    task automatic settle;
        begin
            drive(0,0); repeat(5) checked_tick();
        end
    endtask

    reg order_pulse=0;
    integer m,code,top,level;
    initial begin
        #1;
        for (i=0;i<N;i=i+1) for (j=i;j<N;j=j+1) begin
            bits=(1<<i)|(1<<j);
            for (scenario=0;scenario<4;scenario=scenario+1) begin
                prepare(scenario);
                // Idle and frame-end vectors submit a complete transaction.
                // Mid-frame data may change with VALID low. In recovery no
                // configuration is usable before a fresh clear.
                drive(bits,scenario!=1); checked_tick();
                if (i==j) checked_tick();
                settle();
            end
            if (i==j) diagonal=diagonal+1; else pairs=pairs+1;
            $display("PAIR %0d %0d idle mid end locked PASS",i,j);
        end
        // Both temporal orders: pulse row then column on adjacent clocks.
        // When VALID is held off during a data edit the active fields stay put.
        scenario=4;
        for (i=0;i<N;i=i+1) for (j=0;j<N;j=j+1) begin
            prepare(0); order_pulse=1;
            drive(1<<i,1); checked_tick(); drive(1<<j,1); checked_tick();
            order_pulse=0; settle();
            orders=orders+1;
            $display("ORDER %0d %0d PASS",i,j);
        end
        // VALID plus seven config fields each issue one offer, in either order.
        if (adjacent_accept+adjacent_reject+adjacent_blocked!=2*8*N || !adjacent_blocked)
            $fatal(1,"adjacent offer accounting");
        $display("ORDER_CFG accepted=%0d rejected=%0d blocked=%0d",adjacent_accept,adjacent_reject,adjacent_blocked);
        // All combinations of reset, START, STOP, Break, CLEAR and VALID.
        for (scenario=0;scenario<4;scenario=scenario+1) if (scenario!=2)
            for (code=0;code<64;code=code+1) begin
                prepare(scenario); drive(code<<1,0); checked_tick(); settle(); ctrl=ctrl+1;
            end
        // Explicit data changes with VALID=0, then atomic submission. Test
        // all legal K values, adjacent invalid values, and all align encodings.
        scenario=5; prepare(0);
        for (m=0;m<4;m=m+1) for (code=2499;code<=5001;code=code+1) begin
            mode=m; k=code; top=(m==2)?k:2*k; u=0; v=k; w=top;
            valid=0; checked_tick(); valid=1; checked_tick();
            u=top+1; checked_tick(); u=0;
            v=top+1; checked_tick(); v=k;
            w=top+1; checked_tick();
        end
        start=1; k=5000; mode=0; v=5000; w=10001; checked_tick();
        if (!rejected || running) $fatal(1,"invalid W started old frame");
        // Sweep each action code on all legs, including off and direct drives.
        scenario=6;
        for (m=0;m<2;m=m+1) for (level=0;level<2;level=level+1) begin
            prepare(0); valid=1; rect=m; dead=m?3:0;
            u=level?10000:0; v=u; w=u; checked_tick();
            valid=0; start=1; checked_tick(); start=0;
            for (code=0;code<64;code=code+1) begin phase=code; repeat(5) checked_tick(); end
        end
        // A pending request remains stable across a fractional frame.
        // Change all three compares with K, then reject a running mode edit.
        scenario=7;
        for (m=1;m<=2;m=m+1) begin
            prepare(0); k=3750; mode=m; u=0; v=1777; w=3750;
            valid=1; checked_tick(); valid=0; start=1; checked_tick(); start=0;
            repeat(37) checked_tick();
            k=3656; u=3001; v=3656; w=0; valid=1; repeat(9963) checked_tick();
            if (!applied || !period_evt) $fatal(1,"missing fractional commit");
            valid=0; repeat(57) checked_tick();
            mode=0; valid=1; repeat(9943) checked_tick();
            if (!rejected || !period_evt) $fatal(1,"live mode edit accepted");
            valid=0; repeat(15) checked_tick();
        end
        if (pairs!=105 || diagonal!=15 || orders!=225 || ctrl!=192 || frames==0 || rejects==0)
            $fatal(1,"incomplete coverage");
        $display("PASS matrix: pairs=%0d diagonal=%0d orders=%0d controls=%0d checked_edges=%0d commits=%0d rejects=%0d frames=%0d",
                 pairs,diagonal,orders,ctrl,checks,commits,rejects,frames);
        $finish;
    end
    initial begin #20000000; $fatal(1,"timeout"); end
endmodule
