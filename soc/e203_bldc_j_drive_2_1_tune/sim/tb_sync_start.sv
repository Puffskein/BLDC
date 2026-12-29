`timescale 1ns/1ps
`default_nettype none
// Offline fixture only. Real 100/20 MHz clocks, carrier, deadtime and ADC serial
// timing. Synthetic transducer, STARTUP decisions every 391 RTC ticks
// (+nominal) or accelerated to one decision per PWM frame.
// The companion host executable checks each decision against motor_control.c.
// No motor/analog model and no board top, CPU, ICB or physical gate pads.
module tb_sync_start;
    reg motor=0, sys=0, rst_n=0;
    always #5 motor=~motor;
    always #25 sys=~sys;

    reg cfg=0, clear=0, start=0, locked=1, zero=0, ack=0;
    reg [16:0] request_ccr=120;
    wire [16:0] active_ccr=pwm.compare.ccr_u_q;
    wire [2:0] hi, lo;
    wire run, running, period, applied, rejected, bad_drive, released, pwm_trip;
    wire trigger, fault, synced, miss, cs, sck, frame, err, trip, motor_trip;
    wire [11:0] u, v, w, peak;
    wire [1:0] level;
    wire ready, calibrated, bad;
    reg [2:0] serial=0;

    bldc_pwm_10khz #(.DT_W(12), .FROZEN_CFG(1), .BLANK_FIRST(1)) pwm (
        .clk_motor_i(motor),.rst_motor_ni(rst_n),
        .start_i(start),.stop_i(1'b0),.break_async_i(trip | motor_trip),.clear_trip_i(clear),
        .cfg_valid_i(cfg),.cfg_ready_o(),.cfg_applied_o(applied),.cfg_rejected_o(rejected),
        .rate_code_i(13'd3750),.align_i(2'd0),.dead_ticks_i(12'd100),
        .ccr_u_i(request_ccr),.ccr_v_i(request_ccr),.ccr_w_i(request_ccr),
        .sync_rect_i(1'b0),.phase_cmd_i(6'b00_11_01),.cancel_i(3'b0),
        .running_o(running),.trip_o(pwm_trip),.count_o(),.count_down_o(),
        .period_evt_o(period),.count_step_o(),.pwm_raw_o(),
        .hi_drive_o(hi),.lo_drive_o(lo),.release_done_o(released),
        .break_sync_o(),.bad_drive_o(bad_drive),.run_state_o(run)
    );
    bldc_adc_sync sync_adc (
        .clk_motor_i(motor),.rst_motor_ni(rst_n),.run_i(run),.period_i(period),
        .clk_bus_i(sys),.rst_bus_ni(rst_n),.frame_i(frame),.motor_trip_o(motor_trip),.trigger_o(trigger),
        .fault_o(fault),.synced_o(synced)
    );
    bldc_ads7866 #(.SYNC_TRIGGER(1)) adc (
        .clk_i(sys),.rst_ni(rst_n),.trigger_i(trigger),.miss_o(miss),
        .din_i(serial),.nsel_o(cs),.sck_o(sck),.valid_o(frame),.error_o(err),
        .raw_u_o(u),.raw_v_o(v),.raw_w_o(w)
    );
    // Board diagnostic thresholds, stimulated with synthetic ADC counts.
    bldc_adc_guard #(.HOLD_COUNTS(160),.REDUCE_COUNTS(240),.TRIP_COUNTS(600)) guard (
        .clk_i(sys),.rst_ni(rst_n),.valid_i(frame),.error_i(err | fault | miss),
        .raw_u_i(u),.raw_v_i(v),.raw_w_i(w),.zero_i(zero),.locked_i(locked),
        .ack_i(ack),.peak_o(peak),.level_o(level),.trip_o(trip),.ready_o(ready),
        .calibrated_o(calibrated),.bad_o(bad),.busy_o(),.seq_o(),
        .zero_u_o(),.zero_v_o(),.zero_w_o()
    );

    integer scenario=0, step=0, fd, on_hits=0, slots=0, ntrip=0;
    reg [11:0] stimulus=0;
    reg [1:0] action=0;
    reg hold_marker=0, blank=0;
    reg nominal;
    time epoch, decision;
    localparam integer CONTROL_NS = 391 * 25600;
    time frame_time, first_hold, fault_hold, trip_time;
    task automatic check(input logic ok, input string why);
        if (ok !== 1'b1)
            $fatal(1,"case %0d step %0d at %0d ns: %s",scenario,step,$time,why);
    endtask

    // Synthetic U and V samples have opposite signs relative to zero.
    // The modeled converters hold on SCLK falling edge 3, not on frame valid.
    // Example isolation+device propagation, not measured hardware values.
    wire #30 adc_sck=sck;
    always @(negedge cs) begin : converter
        integer n;
        reg [11:0] su, sv, sw;
        serial=0;
        for (n=1; n<=16; n=n+1) begin
            @(negedge adc_sck or posedge cs);
            if (cs) disable converter;
            if (n==3) begin
                su=2048+stimulus; sv=2048-stimulus; sw=2048;
                hold_marker=1;
                hold_marker <= #50 0;
                if (running && step!=0) begin
                    slots=slots+1;
                    if (slots==1) begin
                        first_hold=$time;
                        check(synced && hi==3'b001 && lo==3'b010,"hold outside U/V conduction");
                        check(first_hold-frame_time >= 1150 && first_hold-frame_time <= 1430,
                              "first hold phase");
                        on_hits=on_hits+1;
                    end else check($time-first_hold==(slots-1)*20000,"slot spacing");
                end
                if (stimulus>=600 && !trip) fault_hold=$time;
            end
            if (n>=4 && n<16) serial <= #145 {sw[15-n],sv[15-n],su[15-n]};
            else serial <= #145 3'd0;
        end
    end

    always @(negedge motor) if (rst_n) begin
        check(!bad_drive && !(|(hi&lo)),"drive overlap");
        if (blank || trip) check({hi,lo}===6'b0,"gate active in blank or after trip");
        if (!locked) check(!bad && !fault && !miss && !err && !motor_trip,"unexpected ADC fault");
    end
    always @(posedge trip) begin
        trip_time=$time;
        ntrip=ntrip+1;
        check(step==6 && peak==600,"wrong cause of trip");
        check(trip_time-fault_hold==13520,"guard latency from model hold");
        #1;
        check({hi,lo}===6'b0,"asynchronous cut failed");
    end
    // Confirm this event cuts an active return leg even though the short
    // high-side pulse has already ended when the ADC result arrives.
    always @(posedge sys) if (!locked && frame && u==2648 && !trip)
        check(hi==3'b000 && lo==3'b010 && running,"no active return leg before trip");

    task automatic begin_start;
        time started;
        begin
            locked=1; rst_n=0; request_ccr=120; action=0; step=0; stimulus=0;
            repeat(5) @(negedge sys); rst_n=1;
            wait(ready && released);
            @(negedge sys); zero=1; @(negedge sys); zero=0;
            wait(calibrated);
            @(negedge sys); locked=0;
            @(negedge motor); clear=1; @(negedge motor); clear=0;
            @(negedge motor); cfg=1; @(negedge motor); cfg=0;
            check(applied && !rejected && !pwm_trip && !trip && active_ccr==120,"arm/config");
            @(negedge motor); blank=1; start=1;
            @(posedge run); started=$time; epoch=$time;
            @(negedge motor); start=0;
            @(posedge period);
            check($time-started==100000 && !trip,"first frame not 100 us");
            blank=0;
        end
    endtask

    task automatic one_step(input integer index, mag, expected_action, expected_request);
        begin
            decision=epoch+index*CONTROL_NS;
            step=index; slots=0; frame_time=$time;
            // 340 ns excursions. The last step of case 2 starts *after* the
            // first hold and persists past the second conversion.
            if (scenario==2 && index==6) begin
                #2100; stimulus=mag; #40000; stimulus=0;
            end else begin
                #1100; stimulus=mag; #340; stimulus=0;
            end
            if (index<6) begin
                if (nominal) begin
                    #(decision-$time);
                    check(slots==1+((decision-first_hold)/20000),"control window slots");
                end else begin
                    #95600;
                    check(slots==5,"frame slots");
                end
                check(!trip && !pwm_trip && running,"premature shutdown");
                check(u==2048 && v==2048 && w==2048,"quiet tail");
            end else begin
                #18000;
                check(trip && pwm_trip && !running && !run,"missing sticky shutdown");
                check(slots==scenario,"trip on wrong slot");
            end
            if (nominal) begin
                if (index==6) #(decision-$time);
                check($time==decision,"control decision timing");
                $display("case=%0d step=%0d decision_ns=%0d slots=%0d",scenario,step,$time,slots);
            end
            check(peak==mag && level==expected_action,"peak or severity");
            action=level;
            case (action)
                0: request_ccr=active_ccr+10;
                1: request_ccr=active_ccr;
                2: request_ccr=active_ccr>30 ? active_ccr-30 : 0;
                3: request_ccr=0;
            endcase
            check(request_ccr==expected_request,"STARTUP demand");
            $fdisplay(fd,"%0d %0d %0d %0d %0d %0d",scenario,step,peak,action,active_ccr,request_ccr);
            $display("case=%0d step=%0d frame_ns=%0d hold_ns=%0d phase_ns=%0d peak=%0d action=%0d CCR=%0d->%0d",
                     scenario,step,frame_time,first_hold,first_hold-frame_time,peak,action,active_ccr,request_ccr);
            @(negedge sys); ack=1; @(negedge sys); ack=0;
            if (index<6) begin
                @(negedge motor); cfg=1;
                @(posedge period); cfg=0;
                check($time-frame_time==(nominal ? 10000000 : 100000) && applied && !rejected && active_ccr==expected_request,
                      "CCR not committed at frame boundary");
            end else begin
                $display("case=%0d fault_hold_ns=%0d trip_ns=%0d delay_ns=%0d",
                         scenario,fault_hold,trip_time,trip_time-fault_hold);
                // No auto-restart on ACK, on quiet data or on clear/start retries.
                #125000;
                @(negedge motor); clear=1; @(negedge motor); clear=0;
                @(negedge motor); start=1; @(negedge motor); start=0;
                #102000;
                check(trip && pwm_trip && !run && !running && peak==0 && level==3,"trip not retained");
            end
        end
    endtask

    initial begin
        fd=$fopen("decisions.txt","w");
        if (!fd) $fatal(1,"cannot open decisions");
        nominal=$test$plusargs("nominal");
        if (nominal) $dumpfile("sync_control.vcd");
        else $dumpfile("sync_start.vcd");
        // Exclude the continuously toggling 100/20 MHz clocks from the long trace.
        $dumpvars(0,scenario,step,calibrated,blank,period,active_ccr,request_ccr,
            hi,lo,synced,trigger,cs,adc_sck,stimulus,hold_marker,frame,u,v,peak,
            level,action,ack,trip,motor_trip,pwm_trip,running);
        for (scenario=1;scenario<=2;scenario=scenario+1) begin
            begin_start();
            one_step(1,20,0,130);
            one_step(2,159,0,140);
            one_step(3,160,1,140);
            one_step(4,240,2,110);
            one_step(5,10,0,120);
            one_step(6,600,3,0);
        end
        $fclose(fd);
        check(on_hits==12 && ntrip==2,"coverage");
        $display("PASS sync_start: 12 U/V on-window holds, 340 ns transients, delayed sustained fault, two sticky trips");
        $finish;
    end
    initial #140000000 $fatal(1,"timeout");
endmodule
`default_nettype wire
