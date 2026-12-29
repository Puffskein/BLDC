`timescale 1ns/1ps
`default_nettype none
// Protocol and fault injection on the ADC clocks only. The synthetic run
// and wrap signals change by NBA, like the registered PWM outputs.
module tb_sync_edges;
    integer phase;
    reg m = 0, b = 0, motor_off = 0, bus_off = 0;
    reg rst_n = 1, run = 0, period = 0, extra = 0, drop = 0;
    reg lock = 1, zero = 0, clean = 0, bad_header = 0;
    always #5 if (!motor_off) m = ~m;
    initial begin
        if (!$value$plusargs("phase=%d",phase)) phase = 0;
        #(5+phase);
        forever begin
            if (!bus_off) b = ~b;
            #25;
        end
    end

    wire trigger, fault, synced, motor_trip, cs, sck, frame, err, miss;
    wire [11:0] u,v,w;
    wire ready, cal, bad, trip;
    bldc_adc_sync scheduler (
        .clk_motor_i(m), .rst_motor_ni(rst_n), .run_i(run), .period_i(period),
        .clk_bus_i(b), .rst_bus_ni(rst_n), .frame_i(frame),
        .trigger_o(trigger), .fault_o(fault), .synced_o(synced), .motor_trip_o(motor_trip));

    // ADC model sends 0000_1000_0000_0000 on all three serial lines.
    integer falls = 0;
    always @(negedge sck or posedge cs or negedge rst_n)
        if (!rst_n || cs) falls <= 0;
        else falls <= falls+1;
    wire [2:0] din = {3{falls == 4 || (bad_header && falls == 1)}};
    bldc_ads7866 #(.SYNC_TRIGGER(1)) reader (
        .clk_i(b), .rst_ni(rst_n), .din_i(din), .trigger_i((trigger && !drop) || extra),
        .nsel_o(cs), .sck_o(sck), .valid_o(frame), .error_o(err), .miss_o(miss),
        .raw_u_o(u), .raw_v_o(v), .raw_w_o(w));
    // Counts are arbitrary test inputs. There are no bridge outputs in this TB.
    bldc_adc_guard #(.HOLD_COUNTS(160), .REDUCE_COUNTS(240), .TRIP_COUNTS(600)) guard (
        .clk_i(b), .rst_ni(rst_n), .valid_i(frame), .error_i(err || fault || miss),
        .raw_u_i(u), .raw_v_i(v), .raw_w_i(w), .zero_i(zero), .locked_i(lock),
        .ack_i(1'b0), .ready_o(ready), .calibrated_o(cal), .bad_o(bad), .trip_o(trip),
        .busy_o(), .seq_o(), .peak_o(), .level_o(), .zero_u_o(), .zero_v_o(), .zero_w_o());

    integer launches, holds, completed, gap_min=99999, gap_max=0, hold_min=99999, hold_max=0;
    time start_at, previous_cs, last_cs, last_frame;
    always @(negedge cs) if (rst_n) begin
        previous_cs = last_cs;
        last_cs = $time;
        launches = launches + 1;
    end
    always @(posedge frame) if (rst_n) begin
        last_frame = $time;
        completed = completed + 1;
        if (clean && (err !== 0 || {u,v,w} !== {3{12'd2048}} || last_frame-last_cs != 16500))
            $fatal(1,"corrupt frame at %0t",$time);
    end
    always @(posedge b) if (rst_n && clean && {fault,miss,trip} !== 0)
        $fatal(1,"spurious bus fault at %0t",$time);
    always @(posedge m) if (rst_n && clean && motor_trip !== 0)
        $fatal(1,"spurious motor trip at %0t",$time);

    // The only phase reference is the stimulus, not an internal counter.
    // Three idle launch events precede every START in the phase sweep.
    always @(negedge sck) if (rst_n && clean && falls == 2) begin : check_hold
        integer spacing, offset;
        holds = holds + 1;
        spacing = last_cs - previous_cs;
        if ($time-last_cs != 3000 || holds != launches) $fatal(1,"bad hold edge");
        if (holds == 4) begin
            if (spacing < 18100 || spacing > 38200) $fatal(1,"START gap %0d ns",spacing);
            if (spacing < gap_min) gap_min = spacing;
            if (spacing > gap_max) gap_max = spacing;
        end else if (holds > 1 && spacing != 20000) $fatal(1,"slot spacing %0d",spacing);
        if (holds >= 4) begin
            offset = ($time-start_at) - 20000*(holds-3);
            if (offset < 1260 || offset > 1310) $fatal(1,"hold offset %0d ns",offset);
            if (offset < hold_min) hold_min = offset;
            if (offset > hold_max) hold_max = offset;
        end
    end

    task automatic reset_both;
        begin
            clean = 0; rst_n = 0; motor_off = 0; bus_off = 0;
            run = 0; period = 0; lock = 1; zero = 0; extra = 0; drop = 0; bad_header = 0;
            repeat(4) @(negedge b);
            @(negedge m); #2;
            if ({trip,motor_trip,ready,cal,bad,synced,frame} !== 0 || cs !== 1)
                $fatal(1,"reset did not clear status");
            launches=0; holds=0; completed=0; previous_cs=0; last_cs=0; last_frame=0;
            rst_n=1;
        end
    endtask
    task automatic sweep(input integer shift);
        begin
            reset_both();
            clean=1;
            // Launch at, just after, midway through, or just before an idle slot.
            repeat(5815+shift) @(posedge m);
            if (ready !== 1 || synced !== 1) $fatal(1,"not tracking before START");
            start_at=$time; run<=1;
            @(posedge m);
            repeat(3) begin
                repeat(9999) @(posedge m);
                period<=1;
                @(posedge m); period<=0;
            end
            run<=0;
            repeat(500) @(posedge m);
            if (holds!=18 || launches!=18 || completed!=17 || synced!==1 || ready!==1)
                $fatal(1,"bad coverage CS=%0d hold=%0d done=%0d",launches,holds,completed);
            clean=0;
        end
    endtask

    // Once per injected fault, calibrate from 64 real SPI frames before
    // unblocking the test guard and start on an arbitrary motor clock.
    task automatic arm_test;
        begin
            reset_both();
            wait (ready && synced);
            @(negedge b); zero=1;
            @(negedge b); zero=0;
            wait (cal);
            @(negedge b); lock=0;
            repeat(40) @(posedge m);
            if ({motor_trip,fault,trip,bad} !== 0) $fatal(1,"test arm failed");
            run<=1;
        end
    endtask
    task automatic sticky(input bit expect_motor);
        begin
            @(negedge m); run=0; period=0;
            repeat(1000) @(posedge b);
            if (trip!==1 || bad!==1 || cal!==0 || (expect_motor && motor_trip!==1))
                $fatal(1,"lost sticky fault on STOP");
        end
    endtask
    task automatic wrong_period(input bit early);
        begin
            arm_test();
            if (early) begin
                repeat(9999) @(posedge m); period<=1;
            end else repeat(10000) @(posedge m);
            // STOP immediately after the bad period was seen.
            @(posedge m); run<=0; period<=0;
            repeat(8) @(posedge b);
            if (motor_trip!==1 || fault!==1 || trip!==1)
                $fatal(1,"wrong/missing wrap not retained, early=%0d",early);
            sticky(1);
        end
    endtask

    time delay_ns;
    initial begin
        #1;
        sweep(0); sweep(1); sweep(790); sweep(1999);
        if (gap_min>18200 || gap_max<38100)
            $fatal(1,"rephase extremes not covered");
        $display("PASS sweep phase=%0d ns, START gaps=%0d..%0d ns, SCK3 at +%0d..%0d ns per 20 us slot",phase,gap_min,gap_max,hold_min,hold_max);
        if ($test$plusargs("faults")) begin
            reset_both();
            motor_off=1;
            repeat(782) @(posedge b);
            if (fault!==1 || synced!==0 || launches!=0) $fatal(1,"missing initial trigger");
            $display("PASS stalled motor100 before first launch");

            reset_both();
            @(posedge m); run<=1;
            repeat(4) @(posedge m);
            if (motor_trip!==1 || completed!=0) $fatal(1,"no first heartbeat");
            $display("PASS rejected RUN before first conversion");

            arm_test();
            @(negedge cs); motor_off=1;
            @(posedge trip); delay_ns=$time-last_cs; #1;
            if (delay_ns<38900 || delay_ns>39100 || fault!==1 || synced!==0)
                $fatal(1,"motor stall not detected by sys20, %0d ns",delay_ns);
            motor_off=0; sticky(0);
            $display("PASS stopped motor100, sys20 guard trip %0d ns after CS",delay_ns);

            arm_test();
            @(negedge b); bus_off=1;
            @(posedge motor_trip); delay_ns=$time-last_frame; #1;
            if (delay_ns<39000 || delay_ns>39100) $fatal(1,"sys20 stall %0d ns",delay_ns);
            bus_off=0; sticky(1);
            $display("PASS stopped sys20, motor trip %0d ns after frame",delay_ns);

            arm_test();
            drop=1;
            @(posedge trigger); @(negedge trigger); #1; drop=0;
            @(posedge motor_trip); #1;
            if (fault!==0 || $time-last_frame>39100) $fatal(1,"lost frame");
            sticky(1);
            $display("PASS one missing conversion while launch clocks continue");

            arm_test();
            @(negedge cs); repeat(7) @(negedge sck);
            @(negedge b); extra=1;
            @(posedge b); if (miss!==1) $fatal(1,"busy trigger accepted");
            @(negedge b); extra=0;
            @(posedge frame); #1;
            if (last_frame-last_cs!=16500 || {u,v,w}!=={3{12'd2048}} || err!==0 || trip!==1)
                $fatal(1,"collision corrupted active conversion");
            sticky(0);
            $display("PASS busy collision, missed launch reported, active frame preserved");

            arm_test();
            bad_header=1;
            @(posedge frame); #1; bad_header=0;
            if (err!==1) $fatal(1,"bad header accepted");
            sticky(0);
            $display("PASS bad header invalidated zero and latched trip");
            wrong_period(1); wrong_period(0);
            $display("PASS early and missing wrap, adjacent STOP, sticky fault");
            arm_test();
            repeat(5000) @(posedge m);
            if ({ready,synced,cal}!==3'b111 || {motor_trip,fault,trip,bad}!==0)
                $fatal(1,"reset recovery failed");
            $display("PASS reset, fresh sampling and recalibration");
        end
        $finish;
    end
    initial #25000000 $fatal(1,"sync edge timeout");
endmodule
`default_nettype wire
