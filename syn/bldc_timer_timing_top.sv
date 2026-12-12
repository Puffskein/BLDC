`timescale 1ns/1ps
`default_nettype none
// Place/route characterization fixture, not the production core or board image.
// Serially load arbitrary source-register values; observe every DUT output through
// destination registers. No constant config, generated clock or false data path.
module bldc_timer_timing_top (
    input wire clk_motor_i,
    input wire rst_motor_ni,
    input wire shift_i,
    input wire serial_i,
    output reg observe_o
);
    (* syn_keep = 1 *) reg [94:0] source_q;
    (* syn_keep = 1 *) reg [46:0] capture_q;
    wire [15:0] count, arr;
    wire [1:0] align_mode;
    wire down, step, period_evt, update_slot;
    wire [2:0] raw, hi, lo;
    // Include the real timer -> update_slot -> apply -> activity-register path.
    // source_q[94] is a held application request, not a CPU/CDC command protocol.
    wire apply = source_q[94] && update_slot;
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            source_q <= 0;
            capture_q <= 0;
            observe_o <= 0;
        end else begin
            if (shift_i) source_q <= {source_q[93:0], serial_i};
            capture_q <= {count, arr, align_mode, down, step, period_evt,
                          update_slot, raw, hi, lo};
            observe_o <= ^capture_q;
        end
    end
    bldc_timer_pwm_harness dut (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni),
        .run_i(source_q[92]), .stop_i(source_q[93]), .cfg_apply_i(apply),
        .psc_next_i(source_q[15:0]), .arr_next_i(source_q[31:16]),
        .align_next_i(source_q[84:83]), .ccr_u_next_i(source_q[48:32]),
        .ccr_v_next_i(source_q[65:49]), .ccr_w_next_i(source_q[82:66]),
        .sync_rect_next_i(source_q[85]), .phase_cmd_i(source_q[91:86]),
        .count_o(count), .arr_active_o(arr), .align_active_o(align_mode),
        .count_down_o(down), .count_step_o(step), .period_evt_o(period_evt),
        .update_slot_o(update_slot), .pwm_raw_o(raw), .hi_req_o(hi), .lo_req_o(lo)
    );
endmodule
`default_nettype wire
