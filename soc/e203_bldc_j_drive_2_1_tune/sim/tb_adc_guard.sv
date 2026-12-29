`timescale 1ns/1ps
`default_nettype none
module tb_adc_guard;
    reg clk = 0, rst_n = 1, valid = 0, err = 0, zero = 0, locked = 1, ack = 0;
    reg [11:0] u = 0, v = 0, w = 0;
    wire [11:0] zu, zv, zw, peak;
    wire [1:0] level, disabled_level;
    wire ready, busy, calibrated, bad, trip, disabled_trip, disabled_cal;
    wire [15:0] seq;
    always #25 clk = ~clk;

    // Use the board diagnostic thresholds. Stimuli are synthetic ADC counts.
    bldc_adc_guard #(.HOLD_COUNTS(160), .REDUCE_COUNTS(240), .TRIP_COUNTS(600)) dut (
        .clk_i(clk), .rst_ni(rst_n), .valid_i(valid), .error_i(err),
        .raw_u_i(u), .raw_v_i(v), .raw_w_i(w),
        .zero_i(zero), .locked_i(locked), .ack_i(ack),
        .zero_u_o(zu), .zero_v_o(zv), .zero_w_o(zw),
        .peak_o(peak), .level_o(level), .ready_o(ready), .busy_o(busy),
        .calibrated_o(calibrated), .bad_o(bad), .trip_o(trip), .seq_o(seq)
    );
    bldc_adc_guard disabled (
        .clk_i(clk), .rst_ni(rst_n), .valid_i(valid), .error_i(err),
        .raw_u_i(u), .raw_v_i(v), .raw_w_i(w),
        .zero_i(zero), .locked_i(locked), .ack_i(ack),
        .zero_u_o(), .zero_v_o(), .zero_w_o(),
        .peak_o(), .level_o(disabled_level), .ready_o(), .busy_o(),
        .calibrated_o(disabled_cal), .bad_o(), .trip_o(disabled_trip), .seq_o()
    );

    task automatic tick;
        begin @(posedge clk); #1; end
    endtask
    task automatic check(input logic condition, input string msg);
        if (condition !== 1'b1) $fatal(1, "%s @ %t", msg, $time);
    endtask
    task automatic reset;
        begin
            locked = 1; ack = 0; zero = 0; valid = 0; err = 0;
            rst_n = 0; tick(); rst_n = 1; tick();
            check(!trip && !ready && !busy && !calibrated && !bad &&
                  level == 3 && seq == 0 && peak == 0, "reset");
        end
    endtask
    task automatic frame(input [11:0] a,b,c);
        begin
            u = a; v = b; w = c; valid = 1;
            tick();
            valid = 0; err = 0; ack = 0;
        end
    endtask
    task automatic request_zero;
        begin zero = 1; tick(); zero = 0; end
    endtask
    task automatic consume;
        begin ack = 1; tick(); ack = 0; end
    endtask
    task automatic calibrate;
        begin
            frame(2048,2048,2048);
            request_zero();
            check(busy && !calibrated && !bad && level == 3, "zero starts");
            repeat (32) begin
                repeat (400) tick();
                frame(2020,2050,2070);
            end
            repeat (31) begin
                repeat (400) tick();
                frame(2021,2048,2038);
            end
            check(busy && !calibrated, "must wait for 64");
            frame(2021,2048,2038);
            check(!busy && !bad && calibrated && !trip && level == 0 &&
                  zu == 2021 && zv == 2049 && zw == 2054, "means and rounding");
            check(disabled_cal && disabled_level == 3 && !disabled_trip,
                  "diagnostics allowed but protection thresholds absent");
        end
    endtask
    task automatic arm;
        begin
            reset(); calibrate();
            locked = 0; tick();
            check(!trip && level == 0 && disabled_trip,
                  "missing thresholds must trip on attempted arm");
        end
    endtask

    initial begin
        if ($test$plusargs("vcd")) begin
            $dumpfile("adc_guard.vcd");
            $dumpvars(0,tb_adc_guard);
        end
        reset(); request_zero();
        check(bad && !busy && !calibrated && !trip, "reject zero before frames");
        frame(0,2048,2048);
        check(!ready && !trip, "locked rail");
        frame(2048,4088,2048);
        check(!ready, "near high rail");
        frame(2048,2048,2048);
        check(ready && seq == 3, "frame counter");
        request_zero(); frame(1791,2048,2048);
        check(ready && bad && !busy && !calibrated, "off-center");
        request_zero(); frame(2048,2048,2048);
        repeat (62) frame(2048,2048,2080);
        frame(2048,2048,2081);
        check(ready && bad && !calibrated && !busy, "last sample too noisy");
        request_zero(); repeat (1024) tick();
        check(!ready && !busy && bad && !trip, "stale during zero");
        calibrate();
        repeat (1023) tick();
        frame(2021,2049,2054);
        check(calibrated && ready && !bad, "frame at deadline");
        err = 1; frame(2021,2049,2054);
        check(!calibrated && !ready && bad && !trip, "locked error invalidates");
        frame(2021,2049,2054);
        check(ready && !calibrated && bad, "no silent re-zero");

        arm();
        frame(1862,2049,2054);
        check(peak == 159 && level == 0, "below hold");
        frame(2021,2209,2054);
        check(peak == 160 && level == 1, "hold positive V");
        frame(2021,2049,2293);
        check(peak == 239 && level == 1 && !trip, "below reduce");
        frame(2021,2049,1814);
        check(peak == 240 && level == 2, "reduce negative W");
        frame(2021,2049,2054);
        check(peak == 240 && level == 2 && !trip, "interval maximum");
        ack = 1; frame(2023,2049,2054);
        check(peak == 2 && level == 0, "ack with new frame");
        frame(2021,1686,2054);
        check(peak == 363 && level == 2 && !trip, "363 should reduce without immediate trip");
        frame(1622,2049,2054);
        check(peak == 399 && level == 2 && !trip, "399 counts");
        frame(1621,2049,2054);
        check(peak == 400 && level == 2 && !trip, "former trip boundary");
        frame(1550,2301,2266);
        check(peak == 471 && level == 2 && !trip, "replayed -471,+252,+212 must reduce");
        frame(1422,2049,2054);
        check(peak == 599 && level == 2 && !trip, "one below trip");
        consume();
        check(peak == 0 && level == 0, "consume");
        ack = 1; frame(1421,2049,2054);
        check(peak == 600 && level == 3 && trip, "ack and negative U trip");
        locked = 1; consume(); request_zero(); frame(2021,2049,2054);
        check(trip && level == 3 && !busy, "sticky trip");

        arm(); ack = 1; err = 1; frame(2021,2049,2054);
        check(trip && !ready && !calibrated && bad, "armed invalid frame");
        arm(); frame(2021,2049,4095);
        check(trip && !ready && !calibrated && bad, "armed rail");
        arm(); frame(2021,2049,2054); repeat (1023) tick();
        check(ready && !trip, "watchdog not early");
        consume();
        check(trip && !ready && !calibrated && bad, "watchdog wins over ACK");
        arm(); request_zero();
        check(trip && !busy && bad, "reject zero while armed");
        reset(); locked = 0; tick();
        check(trip && level == 3, "unqualified arm");
        $display("PASS adc_guard: zero, rails, framing, watchdog, limits, peak, sticky trip, default inhibit");
        $finish;
    end
endmodule
`default_nettype wire
