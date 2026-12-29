`timescale 1ns/1ps
`default_nettype none
// Sticky, set-dominant event bits. Masking must not erase the cause.
// Only the registered single-bit level crosses to the CPU synchronizer.
module bldc_irq (
    input wire clk_motor_i, rst_motor_ni,
    input wire [15:0] event_set_i, enable_i, clear_i,
    output reg [15:0] pending_o, output reg irq_o
);
    wire [15:0] pending_next = (pending_o & ~clear_i) | event_set_i;
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin pending_o <= 0; irq_o <= 0; end
        else begin
            pending_o <= pending_next;
            irq_o <= |(pending_next & enable_i);
        end
    end
endmodule
`default_nettype wire
