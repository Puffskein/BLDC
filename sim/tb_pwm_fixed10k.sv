`timescale 1ns/1ps
module tb_pwm_fixed10k;
    reg clk=0, clock_enabled=1, rst_n=1;
    always #5 if (clock_enabled) clk=~clk;
    reg start=0, stop=0, brk=0, clear_trip=0, valid=0, sync_rect=1;
    reg [12:0] rate=3750;
    reg [1:0] mode=0;
    reg [16:0] u=0, v=0, w=0;
    reg [11:0] dt=0;
    reg [5:0] phase_cmd=6'b01_01_01;
    wire ready, applied, rejected, running, trip, down, step, frame;
    wire [15:0] count;
    wire [2:0] raw, hi_on, lo_on;
    bldc_pwm_10khz dut (
        .clk_motor_i(clk), .rst_motor_ni(rst_n), .start_i(start), .stop_i(stop),
        .break_async_i(brk), .clear_trip_i(clear_trip), .cfg_valid_i(valid),
        .rate_code_i(rate), .align_i(mode), .ccr_u_i(u), .ccr_v_i(v), .ccr_w_i(w),
        .dead_ticks_i(dt), .sync_rect_i(sync_rect), .phase_cmd_i(phase_cmd),
        .cfg_ready_o(ready), .cfg_applied_o(applied), .cfg_rejected_o(rejected),
        .running_o(running), .trip_o(trip), .count_o(count), .count_down_o(down),
        .count_step_o(step), .period_evt_o(frame), .pwm_raw_o(raw),
        .hi_drive_o(hi_on), .lo_drive_o(lo_on)
    );

    task tick; begin @(posedge clk); #1; end endtask
    task halt;
        stop=1; tick(); stop=0;
        if (running !== 0 || {hi_on,lo_on} !== 0) $fatal(1,"STOP did not shut down");
    endtask
    task go;
        start=1; tick(); start=0;
        if (running !== 1 || frame !== 0) $fatal(1,"START/initial boundary");
    endtask
    task send_config(input bit expect_ok);
        valid=1; #1;
        while (ready !== 1'b1) tick();
        tick(); valid=0;
        if (applied !== expect_ok || rejected !== !expect_ok)
            $fatal(1,"config ack mode=%0d rate=%0d expect_ok=%d",mode,rate,expect_ok);
    endtask
    task load_values(input integer k,m,n);
        integer limit;
        rate=k; mode=m; dt=n; sync_rect=1; phase_cmd=6'b01_01_01;
        limit=(m==2)?k:2*k;
        u=limit/4; v=limit/2; w=3*limit/4;
    endtask

    function automatic bit pwm_at(input integer slot, k, m, compare_value);
        case (m)
            0: pwm_at=slot<compare_value;
            1: pwm_at=slot>=2*k-compare_value;
            2: pwm_at=(slot<compare_value || slot>=2*k-compare_value);
            default: pwm_at=0;
        endcase
    endfunction
    integer checked_frames=0, edge_intervals=0;
    // Reference uses elapsed time and a closed-form triangle, not a second accumulator.
    task automatic steady(input integer k,m,n);
        integer t,j,s,prev_slot,which,count_expected,high_age[3],low_age[3];
        integer last_rise[6],per_pin[6];
        reg [2:0] before_raw, wanted;
        reg [5:0] last_pins,pins;
        reg took_step;
        halt(); load_values(k,m,n); send_config(1); go();
        for(j=0;j<3;j=j+1) begin high_age[j]=0; low_age[j]=0; end
        for(j=0;j<6;j=j+1) begin last_rise[j]=-1; per_pin[j]=0; end
        last_pins=0;
        for(t=1;t<=30000;t=t+1) begin
            before_raw=raw; took_step=step; tick();
            s=((t%10000)*k)/5000;
            prev_slot=(((t-1)%10000)*k)/5000;
            if (took_step !== (prev_slot!=s)) $fatal(1,"bad count enable K=%0d t=%0d",k,t);
            case(m)
                0: count_expected=s;
                1: count_expected=2*k-1-s;
                2: count_expected=(s<k)?s:2*k-s;
            endcase
            wanted={pwm_at(s,k,m,w),pwm_at(s,k,m,v),pwm_at(s,k,m,u)};
            if (count!==count_expected || down!==(m==1 || (m==2 && s>=k)) ||
                frame!==(t%10000==0) || raw!==wanted)
                $fatal(1,"carrier/compare K=%0d align=%0d t=%0d CNT=%0d raw=%b",k,m,t,count,raw);
            // At E a drive can turn on only after N+1 consecutive samples
            // requesting that side, including E. A polarity change resets the age.
            for(j=0;j<3;j=j+1) begin
                high_age[j]=before_raw[j]?high_age[j]+1:0;
                low_age[j]=before_raw[j]?0:low_age[j]+1;
                if(hi_on[j] !== (high_age[j]>n) || lo_on[j] !== (low_age[j]>n))
                    $fatal(1,"deadtime K=%0d align=%0d phase=%0d t=%0d",k,m,j,t);
            end
            pins={hi_on,lo_on};
            for(which=0;which<6;which=which+1) begin
                if(t>10000 && pins[which] && !last_pins[which]) begin
                    if(last_rise[which]!=-1) begin
                        if(t-last_rise[which]!=10000) $fatal(1,"output period pin=%0d",which);
                        per_pin[which]=per_pin[which]+1;
                        edge_intervals=edge_intervals+1;
                    end
                    last_rise[which]=t;
                end
            end
            last_pins=pins;
        end
        for(j=0;j<6;j=j+1) if(per_pin[j]!=1) $fatal(1,"missing output edge pair");
        checked_frames=checked_frames+3;
    endtask

    // Submit away from the boundary. Observe the old and new frames on the
    // public outputs, including when only U changes and V/W must not move.
    task automatic change_while_running(input bit rate_change);
        integer t,old_k,new_k,old_u,old_v,old_w,new_u,new_v,new_w,s;
        reg [2:0] expected_raw;
        old_k=rate; old_u=u; old_v=v; old_w=w;
        new_k=rate_change?4999:old_k; new_u=rate_change?500:old_k;
        new_v=rate_change?new_k:old_v; new_w=rate_change?2*new_k:old_w;
        for(t=1;t<=20000;t=t+1) begin
            if(t==313) begin
                rate=new_k; u=new_u; v=new_v; w=new_w; valid=1;
            end
            tick();
            if(t<10000) begin
                s=(t*old_k)/5000;
                expected_raw={pwm_at(s,old_k,0,old_w),pwm_at(s,old_k,0,old_v),pwm_at(s,old_k,0,old_u)};
            end else begin
                s=((t%10000)*new_k)/5000;
                expected_raw={pwm_at(s,new_k,0,new_w),pwm_at(s,new_k,0,new_v),pwm_at(s,new_k,0,new_u)};
            end
            if(frame !== (t%10000==0) || applied !== (t==10000) || rejected !== 0 ||
               count!==s || raw!==expected_raw) $fatal(1,"atomic change t=%0d",t);
            if(t==10000) valid=0;
        end
        checked_frames=checked_frames+2;
    endtask

    integer m;
    initial if ($test$plusargs("wave")) begin
        $dumpfile("pwm_fixed10k.vcd");
        $dumpvars(0,rate,mode,u,v,w,dt,phase_cmd,frame,raw,hi_on,lo_on,trip,running);
    end
    initial begin
        #1; rst_n=0; tick(); rst_n=1; repeat(4) tick();
        if(trip!==1 || {hi_on,lo_on}!==0) $fatal(1,"startup permit");
        clear_trip=1; tick(); clear_trip=0;
        for(m=0;m<=2;m=m+1) begin
            steady(2500,m,0); steady(2501,m,1); steady(3656,m,50);
            steady(3750,m,7); steady(4999,m,1); steady(5000,m,50);
        end
        halt(); load_values(3656,0,5); send_config(1); go();
        change_while_running(0); change_while_running(1);
        // Reject atomic config errors; previous full-scale W remains active.
        rate=5001; send_config(0); rate=2499; send_config(0); rate=4999;
        mode=2; u=0; v=1; w=2; send_config(0); mode=0;
        dt=6; send_config(0); dt=5;
        u=10000; send_config(0); u=0;
        if(raw[2]!==1 || running!==1) $fatal(1,"invalid write changed W");
        valid=1; stop=1; tick(); stop=0; valid=0;
        if(applied!==0 || rejected!==1 || running!==0) $fatal(1,"STOP did not cancel config");
        load_values(3750,2,4095); u=0; v=3750; w=1; send_config(1); go();
        repeat(4095) tick();
        if({hi_on,lo_on}!==0) $fatal(1,"max deadtime too short");
        tick();
        if(hi_on[1:0]!==2'b10 || lo_on[1:0]!==2'b01 || hi_on[2]!==0)
            $fatal(1,"endpoint or narrow pulse");
        // Non-PWM phase actions, and changing target while deadtime is pending.
        halt(); load_values(3750,0,4); sync_rect=0; send_config(1);
        phase_cmd=6'b00_11_01; go(); repeat(5) tick();
        if({hi_on,lo_on}!==6'b001010) $fatal(1,"six-step phase actions");
        phase_cmd=6'b00_11_11; tick(); repeat(2) tick();
        phase_cmd=6'b00_11_10; tick(); repeat(3) tick();
        if(hi_on[0] || lo_on[0]) $fatal(1,"stale pending drive");
        tick(); if(hi_on!==3'b001) $fatal(1,"new target delayed incorrectly");
        // Hold a write in flight, stop the motor clock, then pulse Break.
        valid=1; start=1; clock_enabled=0; #3; brk=1; #1;
        if(trip!==1 || running!==0 || {hi_on,lo_on}!==0) $fatal(1,"async Break");
        #2; brk=0; #40;
        if(trip!==1 || {hi_on,lo_on}!==0) $fatal(1,"trip did not latch");
        clock_enabled=1; repeat(2) tick(); tick();
        if(rejected!==1 || applied!==0) $fatal(1,"stale command after Break");
        valid=0; clear_trip=1; tick();
        if(trip!==1 || running!==0) $fatal(1,"held START rearmed trip");
        start=0; tick();
        if(trip!==1 || running!==0) $fatal(1,"stale CLEAR retried after START fell");
        clear_trip=0; tick(); clear_trip=1; tick(); clear_trip=0; tick();
        if(trip!==0 || running!==0 || {hi_on,lo_on}!==0) $fatal(1,"clear restarted motor");
        go(); repeat(10) tick();
        if(hi_on!==3'b001) $fatal(1,"restart failed");
        rst_n=0; #1;
        if(running!==0 || {hi_on,lo_on}!==0) $fatal(1,"runtime reset");
        $display("PASS: 10 kHz frames=%0d measured_six_output_edge_intervals=%0d; 10000 clocks per frame",checked_frames,edge_intervals);
        $finish;
    end
    initial begin #15000000; $fatal(1,"timeout"); end
endmodule
