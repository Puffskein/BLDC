`timescale 1ns/1ps
`default_nettype none
// Comparison / phase requests only: no timer, deadtime or board output logic.
// The 10 kHz profile guarantees ARR >= 2500. Standalone clients can
// still exercise the legacy ARR=0 comparison convention.
module bldc_pwm #(parameter integer POSITIVE_ARR = 0, parameter integer BANKED_CCR = 0) (
    input  wire        clk_motor_i,
    input  wire        rst_motor_ni,
    input  wire        run_i,
    input  wire        stop_i,
    input  wire [15:0] count_i,
    input  wire [15:0] arr_i,
    input  wire [1:0]  align_i,
    input  wire        count_down_i,
    input  wire        cfg_apply_i,
    input  wire [16:0] ccr_u_next_i,
    input  wire [16:0] ccr_v_next_i,
    input  wire [16:0] ccr_w_next_i,
    input  wire        sync_rect_next_i,
    input  wire [5:0]  phase_cmd_i,
    output wire [2:0]  pwm_raw_o,
    output reg  [2:0]  hi_req_o,
    output reg  [2:0]  lo_req_o,
    // Three copies of the same final verdict, already qualified by STOP.
    input  wire [2:0]  ccr_apply_i
);
    reg [16:0] ccr_u_q, ccr_v_q, ccr_w_q;
    reg sync_rect_q;
    wire [2:0] write_ccr = BANKED_CCR ? ccr_apply_i : {3{!stop_i && cfg_apply_i}};
    wire write_mode = BANKED_CCR ? cfg_apply_i : (!stop_i && cfg_apply_i);
    wire down_compare = (align_i == 2'd2) && (POSITIVE_ARR != 0 || arr_i != 0) && count_down_i;
    // Fold the tie case into the low bit of a single unsigned comparison.
    // {count,1} < {CCR,1} iff count < CCR, {count,0} permits equality.
    wire [17:0] key = {1'b0,count_i,!down_compare};
    assign pwm_raw_o[0] = key < {ccr_u_q,1'b1};
    assign pwm_raw_o[1] = key < {ccr_v_q,1'b1};
    assign pwm_raw_o[2] = key < {ccr_w_q,1'b1};

    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            ccr_u_q <= 0;
            ccr_v_q <= 0;
            ccr_w_q <= 0;
            sync_rect_q <= 0;
        end else begin
            if (write_ccr[0]) ccr_u_q <= ccr_u_next_i;
            if (write_ccr[1]) ccr_v_q <= ccr_v_next_i;
            if (write_ccr[2]) ccr_w_q <= ccr_w_next_i;
            if (write_mode) sync_rect_q <= sync_rect_next_i;
        end
    end

    integer p;
    always @* begin
        hi_req_o = 3'b000;
        lo_req_o = 3'b000;
        if (rst_motor_ni && run_i && !stop_i) begin
            for (p = 0; p < 3; p = p + 1) begin
                case (phase_cmd_i[p*2 +: 2])
                    2'b01: begin
                        hi_req_o[p] = pwm_raw_o[p];
                        lo_req_o[p] = sync_rect_q && !pwm_raw_o[p];
                    end
                    2'b10: hi_req_o[p] = 1'b1;
                    2'b11: lo_req_o[p] = 1'b1;
                    default: begin end
                endcase
            end
        end
    end
endmodule
`default_nettype wire
