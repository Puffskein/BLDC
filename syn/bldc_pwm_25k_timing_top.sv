`timescale 1ns/1ps
// Characterization only. No driver pins, CPU or bus. Keep the serial stimulus,
// both PLL outputs and the real RTC divider observable after optimization.
module bldc_pwm_25k_timing_top (
    input wire clk50_i, reset_btn, shift_i, serial_i,
    output wire rtc_o,
    output reg observe_o
);
    wire motor, sys, sys_n, motor_n, qualified, released;
    wire ready, applied, rejected, running, trip, down, evt, step;
    wire [15:0] count;
    wire [2:0] raw, hi, lo;
    reg [89:0] stim;
    reg [1:0] half_q, input_q;
    reg [33:0] sampled;
    always @(negedge motor) half_q <= {shift_i,serial_i};
    always @(posedge motor) begin
        input_q <= half_q;
        if (input_q[1]) stim <= {stim[88:0],input_q[0]};
        sampled <= {ready,applied,rejected,running,trip,count,down,evt,step,raw,hi,lo,released};
        observe_o <= ^sampled;
    end
    bldc_pwm_25k dut (
        .clk50_i(clk50_i), .rst_ni(!reset_btn), .clk_sys_o(sys), .clk_rtc_o(rtc_o),
        .clk_motor_o(motor), .lock_valid_o(qualified), .rst_sys_no(sys_n),
        .rst_motor_no(motor_n), .release_done_o(released),
        .start_i(stim[0]), .stop_i(stim[1]), .break_async_i(stim[2]),
        .clear_trip_i(stim[3]), .cfg_valid_i(stim[4]), .rate_code_i(stim[17:5]),
        .align_i(stim[19:18]), .ccr_u_i(stim[36:20]), .ccr_v_i(stim[53:37]),
        .ccr_w_i(stim[70:54]), .dead_ticks_i(stim[82:71]), .sync_rect_i(stim[83]),
        .phase_cmd_i(stim[89:84]), .cfg_ready_o(ready), .cfg_applied_o(applied),
        .cfg_rejected_o(rejected), .running_o(running), .trip_o(trip), .count_o(count),
        .count_down_o(down), .period_evt_o(evt), .count_step_o(step), .pwm_raw_o(raw),
        .hi_on_o(hi), .lo_on_o(lo)
    );
endmodule
