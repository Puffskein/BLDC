`timescale 1ns/1ps
`default_nettype none
// Raw Hall edge spacing in motor clock ticks. The independent timebase is
// unaffected by PWM prescaling, period, alignment, run or speed-history clear.
module bldc_speed #(
    parameter integer TIMEOUT_TICKS = 100000000
) (
    input  wire        clk_motor_i,
    input  wire        rst_motor_ni,
    input  wire        clear_i,
    input  wire        hall_update_evt_i,
    input  wire        hall_code_valid_i,
    output reg  [31:0] period_ticks_o,
    output reg         valid_o,
    output reg         timeout_o
);
    // Positive TIMEOUT_TICKS must fit an unsigned 32-bit interval. The
    // subtraction naturally works across a single timestamp wrap.
    reg [31:0] timestamp_q, last_stamp_q;
    reg acquired_q, have_edge_q;
    wire [31:0] elapsed = timestamp_q - last_stamp_q;

    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            timestamp_q <= 32'd0;
            last_stamp_q <= 32'd0;
            acquired_q <= 1'b0;
            have_edge_q <= 1'b0;
            period_ticks_o <= 32'd0;
            valid_o <= 1'b0;
            timeout_o <= 1'b0;
        end else begin
            timestamp_q <= timestamp_q + 1'b1;
            if (clear_i || !hall_code_valid_i || !acquired_q) begin
                // The first valid code after reset, reconfiguration or an
                // illegal code is a baseline, not a measured transition.
                acquired_q <= hall_code_valid_i && !clear_i;
                last_stamp_q <= timestamp_q;
                have_edge_q <= 1'b0;
                period_ticks_o <= 32'd0;
                valid_o <= 1'b0;
                timeout_o <= 1'b0;
            end else if (hall_update_evt_i) begin
                // A real edge exactly at the deadline takes precedence.
                // The first edge following timeout only starts a new pair.
                last_stamp_q <= timestamp_q;
                have_edge_q <= 1'b1;
                period_ticks_o <= have_edge_q ? elapsed : 32'd0;
                valid_o <= have_edge_q;
                timeout_o <= 1'b0;
            end else if (elapsed >= TIMEOUT_TICKS) begin
                have_edge_q <= 1'b0;
                period_ticks_o <= 32'd0;
                valid_o <= 1'b0;
                timeout_o <= 1'b1;
            end
        end
    end
endmodule
`default_nettype wire
