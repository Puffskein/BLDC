`timescale 1ns/1ps
module tb_pwm_config_commutation_limits;
    reg clk=0, rst_n=1, start=0, stop=0, brk=0, clear_trip=0;
    reg valid=0, sync_rect=0;
    reg [12:0] k=5000;
    reg [1:0] align_mode=0;
    reg [16:0] ccr_u=2500, ccr_v=2500, ccr_w=2500;
    reg [5:0] phase_cmd=6'b00_11_01;
    wire ready, applied, rejected, running, trip, frame;
    wire [2:0] raw, hi_drive, lo_drive;
    wire [15:0] count;
    always #5 clk=~clk;

    bldc_pwm_10khz dut (
        .clk_motor_i(clk), .rst_motor_ni(rst_n), .start_i(start), .stop_i(stop),
        .break_async_i(brk), .clear_trip_i(clear_trip), .cfg_valid_i(valid),
        .cfg_ready_o(ready), .cfg_applied_o(applied), .cfg_rejected_o(rejected),
        .rate_code_i(k), .align_i(align_mode), .ccr_u_i(ccr_u), .ccr_v_i(ccr_v),
        .ccr_w_i(ccr_w), .dead_ticks_i(12'd50), .sync_rect_i(sync_rect),
        .phase_cmd_i(phase_cmd), .running_o(running), .trip_o(trip),
        .period_evt_o(frame), .count_o(count), .pwm_raw_o(raw),
        .hi_drive_o(hi_drive), .lo_drive_o(lo_drive)
    );

    task tick;
        begin @(posedge clk); #1; end
    endtask

    function automatic [5:0] sector(input integer n);
        case (n)
            0: sector=6'b00_11_01;
            1: sector=6'b11_00_01;
            2: sector=6'b11_01_00;
            3: sector=6'b00_01_11;
            4: sector=6'b01_00_11;
            default: sector=6'b01_11_00;
        endcase
    endfunction

    task automatic check_simultaneous_start;
        integer t, high_ticks;
        begin
            // Use a different rate and alignment from reset, and measure the first frame.
            k=3750; align_mode=1; sync_rect=1; phase_cmd=6'b01_01_01;
            ccr_u=1875; ccr_v=3750; ccr_w=5625;
            valid=1; start=1; tick();
            if ({applied,rejected,running,trip}!==4'b1010 || count!==7499 || raw!==0)
                $fatal(1,"first valid CFG + START did not launch the new right-aligned frame");
            valid=0; start=0; high_ticks=0;
            for (t=1;t<=10000;t=t+1) begin
                tick();
                if ({running,trip,applied,rejected}!==4'b1000 || frame!==(t==10000) ||
                    count!==(7499-((t%10000)*3)/4) ||
                    raw!=={t>=2500 && t<10000,t>=5000 && t<10000,t>=7500 && t<10000})
                    $fatal(1,"first frame did not use new K/CCR/alignment at t=%0d",t);
                high_ticks=high_ticks+hi_drive[0];
            end
            if (high_ticks!==2450) $fatal(1,"first-frame U gate pulse: %0d clocks",high_ticks);
            $display("PASS valid first CFG + START: applied=1 rejected=0 running=1; new K=3750, right-aligned 10000-clock first frame, U high=2450 clocks after deadtime");

            stop=1; tick(); stop=0;
            k=5001; align_mode=0; ccr_u=0; valid=1; start=1; tick();
            if ({applied,rejected,running,trip}!==4'b0100 || {hi_drive,lo_drive}!==0 ||
                dut.rate_q!==3750 || dut.compare.ccr_u_q!==1875)
                $fatal(1,"invalid replacement + START started or changed the retained config");
            valid=0;
            repeat (64) begin
                tick();
                if ({running,frame,applied,rejected,hi_drive,lo_drive}!==0)
                    $fatal(1,"held START retriggered after rejected configuration");
            end
            $display("PASS invalid CFG + START after STOP: applied=0 rejected=1 running=0; six drives off, old K/CCR retained, held START did not retry");
            start=0; tick(); start=1; tick();
            if (running!==1 || count!==7499) $fatal(1,"fresh standalone START after reject");
            start=0; stop=1; tick(); stop=0;
        end
    endtask

    task automatic check_config_and_sectors;
        integer t, selected, switches;
        reg should_apply, should_reject;
        begin
            k=5000; align_mode=0; sync_rect=0; phase_cmd=sector(0);
            ccr_u=2500; ccr_v=2500; ccr_w=2500;
            valid=1; tick();
            if ({applied,rejected,running}!==3'b100) $fatal(1,"idle configuration");
            tick();
            if (applied!==1) $fatal(1,"continuously valid, ready on a second edge");
            valid=0; start=1; tick(); start=0;
            if (running!==1) $fatal(1,"fresh START after configuration");
            selected=0; switches=0;
            for (t=1;t<=30001;t=t+1) begin
                // Exercise sector changes during a frame and next to its last edge.
                if (t%1801==0 || t==9999 || t==10000 || t==10001) begin
                    selected=(selected+1)%6;
                    phase_cmd=sector(selected);
                    switches=switches+1;
                end
                case (t)
                    300: begin k=4000; valid=1; end // producer withdraws too soon
                    301: valid=0;
                    9999: begin k=3750; ccr_u=1875; valid=1; end
                    10001: begin valid=0; end
                    10002: begin k=5001; valid=1; end // just missed the boundary
                    20001: begin k=5000; ccr_u=2500; valid=1; end // next transaction
                endcase
                #1;
                if (ready!==(t%10000==0)) $fatal(1,"ready t=%0d",t);
                should_apply=(t==10000 || t==30000);
                should_reject=(t==20000);
                tick();
                if (t==30000) valid=0;
                if (applied!==should_apply || rejected!==should_reject ||
                    frame!==(t%10000==0) || running!==1 || trip!==0 ||
                    (hi_drive & lo_drive)!==0) $fatal(1,"frame or running t=%0d",t);
                if (dut.rate_q!==((t>=10000 && t<30000)?3750:5000))
                    $fatal(1,"unexpected active K at t=%0d",t);
            end
            valid=1; stop=1; tick();
            if ({applied,rejected,running,trip}!==4'b0100) $fatal(1,"STOP priority");
            stop=0; valid=0; tick();
            start=1; tick(); start=0;
            if (running!==1 || dut.rate_q!==5000) $fatal(1,"restart after STOP");
            #1; brk=1; #1;
            if ({running,trip,hi_drive,lo_drive}!==8'b01000000) $fatal(1,"async Break");
            brk=0; repeat (4) tick(); clear_trip=1; tick(); clear_trip=0;
            if ({running,trip}!==0) $fatal(1,"clear alone restarted");
            $display("PASS configuration and START ordering, held/withdrawn valid, frame boundaries, STOP and Break; %0d six-step sector changes without loss of RUN",switches);
        end
    endtask

    // U high-side PWM, V fixed return, W open. U's low side is not commanded.
    task automatic check_six_step_duty(input integer compare_value);
        integer i, high_ticks, expected;
        begin
            stop=1; tick(); stop=0;
            align_mode=0; k=5000; sync_rect=0; phase_cmd=sector(0);
            ccr_u=compare_value; valid=1; tick(); valid=0;
            if (applied!==1) $fatal(1,"six-step duty setup");
            start=1; tick(); start=0;
            repeat (10000) tick(); high_ticks=0;
            for (i=1;i<=10000;i=i+1) begin
                tick();
                if ({running,trip}!==2'b10 || lo_drive!==3'b010 || hi_drive[2:1]!==0)
                    $fatal(1,"six-step PWM, return or open phase");
                high_ticks=high_ticks+hi_drive[0];
            end
            expected=(compare_value>50)?compare_value-50:0;
            if (high_ticks!==expected) $fatal(1,"six-step U high ticks");
            phase_cmd=0; tick();
            if ({running,trip,hi_drive,lo_drive}!==8'b10000000)
                $fatal(1,"all phases off incorrectly affected RUN");
            $display("six-step async rectification CCR_U=%0d U high=%0d ticks, V low held, W open; all-off command preserved RUN",compare_value,high_ticks);
        end
    endtask

    // At K=5000 the raw high interval lasts CCR clocks (edge aligned) or
    // 2*CCR clocks (center aligned). Count the logical outputs over a steady frame.
    task automatic check_limits(input integer mode, input integer u, v, w);
        integer t, phase, width, compare_value;
        integer high_ticks[3], low_ticks[3];
        begin
            stop=1; tick(); stop=0;
            k=5000; align_mode=mode; sync_rect=1; phase_cmd=6'b01_01_01;
            ccr_u=u; ccr_v=v; ccr_w=w; valid=1; tick(); valid=0;
            if (applied!==1) $fatal(1,"limit setup");
            start=1; tick(); start=0;
            repeat (10000) tick();
            for (phase=0;phase<3;phase=phase+1) begin
                high_ticks[phase]=0; low_ticks[phase]=0;
            end
            for (t=1;t<=10000;t=t+1) begin
                tick();
                if ({running,trip}!==2'b10 || (hi_drive & lo_drive)!==0 ||
                    frame!==(t==10000)) $fatal(1,"limit frame");
                for (phase=0;phase<3;phase=phase+1) begin
                    high_ticks[phase]=high_ticks[phase]+hi_drive[phase];
                    low_ticks[phase]=low_ticks[phase]+lo_drive[phase];
                end
            end
            for (phase=0;phase<3;phase=phase+1) begin
                case (phase)
                    0: compare_value=u;
                    1: compare_value=v;
                    2: compare_value=w;
                endcase
                width=(mode==2)?2*compare_value:compare_value;
                if (high_ticks[phase]!==((width>50)?width-50:0) ||
                    low_ticks[phase]!==((10000-width>50)?9950-width:0))
                    $fatal(1,"width mode=%0d CCR=%0d hi=%0d lo=%0d",mode,compare_value,high_ticks[phase],low_ticks[phase]);
                $display("mode=%0d CCR=%0d rawHigh=%0d hi=%0d lo=%0d (10 ns ticks)",mode,compare_value,width,high_ticks[phase],low_ticks[phase]);
            end
        end
    endtask

    integer m;
    initial begin
        #1; rst_n=0; tick(); rst_n=1; repeat (4) tick();
        clear_trip=1; tick(); clear_trip=0;
        if ($test$plusargs("start_wave")) begin
            $dumpfile("pwm_cfg_start.vcd");
            $dumpvars(0,clk,start,stop,valid,ready,applied,rejected,running,trip,
                      k,dut.rate_q,ccr_u,dut.compare.ccr_u_q,count,frame,raw,hi_drive,lo_drive);
        end
        check_simultaneous_start();
        if ($test$plusargs("start_wave")) $dumpoff;
        check_config_and_sectors();
        for (m=0;m<2;m=m+1) begin
            check_limits(m,49,50,51);
            check_limits(m,9949,9950,9951);
        end
        check_limits(2,24,25,26);
        check_limits(2,4974,4975,4976);
        check_limits(0,200,5000,9800);
        check_limits(2,100,2500,4900);
        check_six_step_duty(0);
        check_six_step_duty(200);
        check_six_step_duty(9800);
        $display("PASS all steady bridge pulse widths");
        $finish;
    end
    initial begin #3000000; $fatal(1,"timeout"); end
endmodule
