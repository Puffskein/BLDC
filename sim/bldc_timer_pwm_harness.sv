`timescale 1ns/1ps
`default_nettype none
// Wiring-only test/synthesis top, NOT bldc_core or a replacement CDC owner.
module bldc_timer_pwm_harness (
    input wire clk_motor_i, rst_motor_ni, run_i, stop_i, cfg_apply_i,
    input wire [15:0] psc_next_i, arr_next_i,
    input wire [1:0] align_next_i,
    input wire [16:0] ccr_u_next_i, ccr_v_next_i, ccr_w_next_i,
    input wire sync_rect_next_i,
    input wire [5:0] phase_cmd_i,
    output wire [15:0] count_o, arr_active_o,
    output wire [1:0] align_active_o,
    output wire count_down_o, count_step_o, period_evt_o, update_slot_o,
    output wire [2:0] pwm_raw_o, hi_req_o, lo_req_o
);
    bldc_timer timer (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni),
        .run_i(run_i), .stop_i(stop_i), .cfg_apply_i(cfg_apply_i),
        .psc_next_i(psc_next_i), .arr_next_i(arr_next_i), .align_next_i(align_next_i),
        .count_o(count_o), .count_down_o(count_down_o), .count_step_o(count_step_o),
        .period_evt_o(period_evt_o), .update_slot_o(update_slot_o),
        .arr_active_o(arr_active_o), .align_active_o(align_active_o)
    );
    bldc_pwm pwm (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni),
        .run_i(run_i), .stop_i(stop_i), .cfg_apply_i(cfg_apply_i),
        .count_i(count_o), .arr_i(arr_active_o), .align_i(align_active_o),
        .count_down_i(count_down_o), .ccr_u_next_i(ccr_u_next_i),
        .ccr_v_next_i(ccr_v_next_i), .ccr_w_next_i(ccr_w_next_i),
        .sync_rect_next_i(sync_rect_next_i), .phase_cmd_i(phase_cmd_i),
        .pwm_raw_o(pwm_raw_o), .hi_req_o(hi_req_o), .lo_req_o(lo_req_o)
    );
endmodule
`default_nettype wire
