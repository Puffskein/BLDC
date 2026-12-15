`timescale 1ns/1ps
`default_nettype none
// Logical active-high break. No physical pin polarity is assumed.
// A short assertion latches even if clk_motor stops. Release is supervised.
// This RTL requires board-specific mapping, pulse and timing verification.
module bldc_break (
    input wire clk_motor_i, rst_motor_ni, break_async_i, clear_break_i,
    output reg trip_o, output wire released_o
);
    // Pulse capture is async-set, synchronously cleared. The raw pin also
    // masks the output directly; firmware is never in the shutdown path.
    bldc_cdc_reset_sync u_release (
        .clk_i(clk_motor_i), .async_rst_ni(rst_motor_ni && !break_async_i),
        .rst_no(released_o));
    always @(posedge clk_motor_i or posedge break_async_i) begin
        if (break_async_i) trip_o <= 1'b1;
        else if (!rst_motor_ni) trip_o <= 1'b0;
        else if (clear_break_i && released_o) trip_o <= 1'b0;
    end
endmodule
`default_nettype wire
