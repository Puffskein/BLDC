`timescale 1ns/1ps
// Standalone timing fixture, no board drive or motor pin mapping.
module bldc_core_timing_top (
    input wire clk_motor_i, rst_motor_ni, shift_i, serial_i,
    output reg observe_o
);
    reg [1:0] scan_half_q, scan_q;
    reg [145:0] stimulus;
    wire cr, cd, mr, md, ack, sr, sd, irq;
    wire [3:0] result, reply;
    wire [47:0] snap;
    wire [2:0] hi, lo;
    reg [71:0] observed;
    reg [8:0] parity;
    integer i;
    always @(negedge clk_motor_i) scan_half_q <= {shift_i,serial_i};
    always @(posedge clk_motor_i) begin
        scan_q <= scan_half_q;
        if (scan_q[1]) stimulus <= {stimulus[144:0],scan_q[0]};
        observed <= {cr,cd,result,mr,md,reply,ack,sr,sd,snap,irq,hi,lo,2'b00};
        for (i=0; i<9; i=i+1) parity[i] <= ^observed[8*i+:8];
        observe_o <= ^parity;
    end
    bldc_core dut (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni), .safe_async_ni(1'b1),
        .cfg_valid_i(stimulus[0]), .cfg_data_i(stimulus[103:1]),
        .cfg_ready_o(cr), .cfg_done_o(cd), .cfg_result_o(result),
        .cmd_valid_i(stimulus[104]), .cmd_opcode_i(stimulus[107:105]),
        .cmd_arg_i(stimulus[139:108]), .cmd_ready_o(mr), .cmd_done_o(md), .cmd_result_o(reply),
        .stop_req_i(stimulus[140]), .stop_ack_o(ack),
        .snap_valid_i(stimulus[141]), .snap_ready_o(sr), .snap_done_o(sd), .snap_data_o(snap),
        .hall_async_i(stimulus[144:142]), .break_async_i(stimulus[145]),
        .irq_motor_o(irq), .hi_on_o(hi), .lo_on_o(lo)
    );
endmodule
