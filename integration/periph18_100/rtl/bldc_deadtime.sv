`timescale 1ns/1ps
`default_nettype none
// One motor-clock cycle per tick. A new request at E0 can turn on at E0+N.
module bldc_deadtime #(parameter integer DT_W = 12) (
    input  wire clk_motor_i, rst_motor_ni, kill_i,
    input  wire hi_req_i, lo_req_i,
    input  wire [DT_W-1:0] dead_ticks_i,
    output wire hi_drive_o, lo_drive_o
);
    wire [1:0] request = {hi_req_i, lo_req_i};
    reg [1:0] target_q, drive_q;
    reg [DT_W-1:0] remaining_q;

    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            target_q <= 0;
            drive_q <= 0;
            remaining_q <= 0;
        end else if (kill_i || request == 2'b00 || request == 2'b11) begin
            target_q <= 0;
            drive_q <= 0;
            remaining_q <= 0;
        end else if (request != target_q) begin
            target_q <= request;
            remaining_q <= dead_ticks_i;
            drive_q <= (dead_ticks_i == 0) ? request : 2'b00;
        end else if (remaining_q != 0) begin
            remaining_q <= remaining_q - 1'b1;
            if (remaining_q == 1)
                drive_q <= target_q;
        end
    end
    assign {hi_drive_o, lo_drive_o} = drive_q;
endmodule
`default_nettype wire
