`timescale 1ns/1ps
// Registered standalone timing fixture. Use timer_pnr.cst/.sdc, not a motor board.
module bldc_pwm_10khz_timing_top (
    input wire clk_motor_i, rst_motor_ni, shift_i, serial_i,
    output reg observe_o
);
    reg [89:0] stimulus;
    wire ready, applied, rejected, running, trip, down, period_evt, step;
    wire [15:0] count;
    wire [2:0] raw, hi_on, lo_on;
    reg [32:0] sampled;
    // Fixture serial inputs launch on the rising edge specified by the SDC.
    // Sample halfway through their valid window, then fan out on a full cycle.
    reg [1:0] scan_half_q, scan_q;
    always @(negedge clk_motor_i) scan_half_q <= {shift_i, serial_i};
    always @(posedge clk_motor_i) begin
        scan_q <= scan_half_q;
        if (scan_q[1]) stimulus <= {stimulus[88:0], scan_q[0]};
        sampled <= {ready, applied, rejected, running, trip, count, down,
                    period_evt, step, raw, hi_on, lo_on};
        observe_o <= ^sampled;
    end
    bldc_pwm_10khz dut (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni),
        .start_i(stimulus[0]), .stop_i(stimulus[1]), .break_async_i(stimulus[2]),
        .clear_trip_i(stimulus[3]), .cfg_valid_i(stimulus[4]), .rate_code_i(stimulus[17:5]),
        .align_i(stimulus[19:18]), .ccr_u_i(stimulus[36:20]), .ccr_v_i(stimulus[53:37]),
        .ccr_w_i(stimulus[70:54]), .dead_ticks_i(stimulus[82:71]), .sync_rect_i(stimulus[83]),
        .phase_cmd_i(stimulus[89:84]), .cfg_ready_o(ready), .cfg_applied_o(applied),
        .cfg_rejected_o(rejected), .running_o(running), .trip_o(trip), .count_o(count),
        .release_done_o(),
        .count_down_o(down), .period_evt_o(period_evt), .count_step_o(step),
        .pwm_raw_o(raw), .hi_drive_o(hi_on), .lo_drive_o(lo_on)
    );
endmodule
