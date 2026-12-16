`timescale 1ns/1ps
`default_nettype none
module tb_hall_speed;
    localparam integer TIMEOUT = 20;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0, cfg = 1'b0, clear_speed = 1'b0;
    reg [2:0] pins = 3'b001;
    reg [15:0] filter_ticks = 16'd3;
    reg [7:0] mask = 8'h7e; // Test fixture only, not a motor-specific map.
    wire [2:0] state;
    wire sample_valid, code_valid, updated, illegal, change_now;
    wire [15:0] seq;
    wire [31:0] period;
    wire speed_valid, timed_out;
    integer cycles = 0, events = 0;
    reg before_edge;

    bldc_hall hall (
        .clk_motor_i(clk), .rst_motor_ni(rst_n), .hall_async_i(pins),
        .cfg_apply_i(cfg), .filter_ticks_next_i(filter_ticks),
        .valid_mask_next_i(mask), .hall_state_o(state),
        .hall_sample_valid_o(sample_valid), .hall_code_valid_o(code_valid),
        .hall_update_evt_o(updated), .hall_seq_o(seq),
        .hall_invalid_o(illegal), .hall_change_now_o(change_now)
    );
    bldc_speed #(.TIMEOUT_TICKS(TIMEOUT)) speed (
        .clk_motor_i(clk), .rst_motor_ni(rst_n), .clear_i(clear_speed),
        .hall_update_evt_i(updated), .hall_code_valid_i(code_valid),
        .period_ticks_o(period), .valid_o(speed_valid), .timeout_o(timed_out)
    );

    task automatic tick;
        begin
            @(posedge clk);
            before_edge = change_now;
            #1;
            cycles = cycles + 1;
            if (updated !== before_edge)
                $fatal(1, "pre-edge sample strobe mismatch at cycle %0d", cycles);
            if (updated) events = events + 1;
            if (rst_n && seq !== events[15:0])
                $fatal(1, "sequence changed without an event at cycle %0d", cycles);
            if (rst_n && ({sample_valid, code_valid, illegal} !== 3'b000) &&
                ({sample_valid, code_valid, illegal} !== 3'b110) &&
                ({sample_valid, code_valid, illegal} !== 3'b101))
                $fatal(1, "invalid Hall qualifiers at cycle %0d", cycles);
        end
    endtask

    task automatic quiet(input integer n);
        integer k;
        begin
            for (k=0; k<n; k=k+1) begin
                tick();
                if (updated !== 1'b0) $fatal(1, "unexpected Hall event at cycle %0d", cycles);
            end
        end
    endtask

    task automatic configure(input [15:0] ticks, input [7:0] bits);
        begin
            filter_ticks = ticks;
            mask = bits;
            cfg = 1'b1;
            quiet(1);
            cfg = 1'b0;
        end
    endtask

    task automatic confirm(input [2:0] code, input integer n);
        begin
            pins = code;
            quiet(n + 1); // two sync stages followed by N samples, last on tick below
            tick();
            if (!updated || state !== code || !sample_valid ||
                code_valid !== mask[code] || illegal !== !mask[code])
                $fatal(1, "wrong stable code or validity at cycle %0d", cycles);
        end
    endtask

    task automatic check_speed(input expected_valid, input expected_timeout, input [31:0] ticks);
        begin
            if ({speed_valid, timed_out, period} !== {expected_valid, expected_timeout, ticks})
                $fatal(1, "cycle %0d speed=%b timeout=%b ticks=%0d", cycles, speed_valid, timed_out, period);
        end
    endtask

    initial begin
        quiet(2);
        rst_n = 1'b1;
        quiet(6);
        if (sample_valid || invalid_reset()) $fatal(1, "spurious initial sample");
        configure(3, 8'h7e);
        confirm(3'b001, 3);
        quiet(1);
        check_speed(0, 0, 0);
        // A two-tick disturbance must not pass a three-sample filter.
        pins = 3'b111;
        quiet(2);
        pins = 3'b001;
        quiet(5);
        if (!code_valid || state != 1 || seq != 1) $fatal(1, "short pulse escaped the filter");
        confirm(3'b101, 3);
        quiet(1);
        check_speed(0, 0, 0);
        quiet(2);
        confirm(3'b100, 3);
        quiet(1);
        check_speed(1, 0, 8);
        configure(3, 8'h7e);
        if (!sample_valid || seq != 3) $fatal(1, "identical commit lost position");
        check_speed(1, 0, 8);
        confirm(3'b000, 3);
        quiet(1);
        check_speed(0, 0, 0);
        confirm(3'b010, 3);
        quiet(1);
        check_speed(0, 0, 0);
        confirm(3'b011, 3);
        quiet(1);
        check_speed(0, 0, 0);
        confirm(3'b001, 3);
        quiet(1);
        check_speed(1, 0, 6);
        quiet(TIMEOUT - 1);
        check_speed(1, 0, 6);
        quiet(1);
        check_speed(0, 1, 0);
        confirm(3'b101, 3);
        quiet(1);
        check_speed(0, 0, 0);
        quiet(TIMEOUT - 6);
        confirm(3'b100, 3);
        quiet(1);
        check_speed(1, 0, TIMEOUT);
        clear_speed = 1'b1;
        quiet(1);
        clear_speed = 1'b0;
        check_speed(0, 0, 0);
        configure(0, 8'h00);
        if (sample_valid || seq != 9) $fatal(1, "configuration failed to invalidate prior sample");
        confirm(3'b100, 1);
        if (!illegal || seq != 10) $fatal(1, "new mask not applied");
        configure(1, 8'h7e);
        confirm(3'b100, 1);
        quiet(1);
        // Exercise modulo timestamp subtraction without waiting 2^32 cycles.
        @(negedge clk);
        speed.timestamp_q = 32'hffff_fffb;
        confirm(3'b110, 1);
        quiet(1);
        check_speed(0, 0, 0);
        confirm(3'b010, 1);
        quiet(1);
        check_speed(1, 0, 4);
        configure(16'hffff, 8'h7e);
        confirm(3'b010, 65535);
        quiet(2);
        if (events != 14) $fatal(1, "unexpected total event count %0d", events);
        rst_n = 1'b0;
        #1;
        if (sample_valid || invalid_reset()) $fatal(1, "reset left stale outputs");
        $display("PASS: tb_hall_speed cycles=%0d events=%0d", cycles, events);
        $finish;
    end

    function automatic invalid_reset;
        invalid_reset = {state, seq, code_valid, illegal, updated, change_now,
                         speed_valid, timed_out, period} !== 0;
    endfunction
endmodule
`default_nettype wire
