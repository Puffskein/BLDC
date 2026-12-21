`timescale 1ns/1ps
`default_nettype none
// Standalone clock/PWM integration. Other than clk50, reset and Break,
// all inputs are driven in the CLKOUT1 domain. No bus, no CPU and no CDC
// data channel. hi_on/lo_on are logical enables, not driver pin levels.
module bldc_pwm_25k #(parameter integer DT_W = 12) (
    input wire clk50_i, rst_ni, break_async_i,
    input wire start_i, stop_i, clear_trip_i, cfg_valid_i,
    input wire [12:0] rate_code_i,
    input wire [1:0] align_i,
    input wire [16:0] ccr_u_i, ccr_v_i, ccr_w_i,
    input wire [DT_W-1:0] dead_ticks_i,
    input wire sync_rect_i,
    input wire [5:0] phase_cmd_i,
    output wire clk_sys_o, clk_motor_o, clk_rtc_o, lock_valid_o,
    output wire rst_sys_no, rst_motor_no, release_done_o,
    output wire cfg_ready_o, cfg_applied_o, cfg_rejected_o,
    output wire running_o, trip_o, period_evt_o,
    output wire [15:0] count_o,
    output wire count_down_o, count_step_o,
    output wire [2:0] pwm_raw_o, hi_on_o, lo_on_o
);
    bldc_pll_25k u_clk (
        .clk50_i(clk50_i), .rst_ni(rst_ni),
        .clk_sys_o(clk_sys_o), .clk_motor_o(clk_motor_o), .clk_rtc_o(clk_rtc_o),
        .rst_sys_no(rst_sys_no), .rst_motor_no(rst_motor_no), .lock_valid_o(lock_valid_o)
    );

    // Loss of lock clears configuration as well as the run latch. Break
    // alone keeps the configuration. Neither event can request a restart.
    bldc_pwm_10khz #(.DT_W(DT_W)) u_pwm (
        .clk_motor_i(clk_motor_o), .rst_motor_ni(rst_motor_no),
        .break_async_i(break_async_i), .clear_trip_i(clear_trip_i),
        .start_i(start_i), .stop_i(stop_i), .cfg_valid_i(cfg_valid_i),
        .rate_code_i(rate_code_i), .align_i(align_i),
        .ccr_u_i(ccr_u_i), .ccr_v_i(ccr_v_i), .ccr_w_i(ccr_w_i),
        .dead_ticks_i(dead_ticks_i), .sync_rect_i(sync_rect_i), .phase_cmd_i(phase_cmd_i),
        .cfg_ready_o(cfg_ready_o), .cfg_applied_o(cfg_applied_o),
        .cfg_rejected_o(cfg_rejected_o), .release_done_o(release_done_o),
        .running_o(running_o), .trip_o(trip_o), .period_evt_o(period_evt_o),
        .count_o(count_o), .count_down_o(count_down_o), .count_step_o(count_step_o),
        .pwm_raw_o(pwm_raw_o), .hi_drive_o(hi_on_o), .lo_drive_o(lo_on_o)
    );
endmodule
`default_nettype wire
