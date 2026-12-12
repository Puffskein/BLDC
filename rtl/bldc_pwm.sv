`timescale 1ns/1ps
`default_nettype none
// Comparison / phase requests only: no timer, deadtime or board output logic.
module bldc_pwm (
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
    output reg  [2:0]  lo_req_o
);
    reg [16:0] ccr_u_q, ccr_v_q, ccr_w_q;
    reg sync_rect_q;
    wire down_compare = (align_i == 2'd2) && (arr_i != 0) && count_down_i;
    wire [16:0] count_ext = {1'b0, count_i};
    assign pwm_raw_o[0] = down_compare ? (count_ext <= ccr_u_q) : (count_ext < ccr_u_q);
    assign pwm_raw_o[1] = down_compare ? (count_ext <= ccr_v_q) : (count_ext < ccr_v_q);
    assign pwm_raw_o[2] = down_compare ? (count_ext <= ccr_w_q) : (count_ext < ccr_w_q);

    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            ccr_u_q <= 0;
            ccr_v_q <= 0;
            ccr_w_q <= 0;
            sync_rect_q <= 0;
        end else if (!stop_i && cfg_apply_i) begin
            ccr_u_q <= ccr_u_next_i;
            ccr_v_q <= ccr_v_next_i;
            ccr_w_q <= ccr_w_next_i;
            sync_rect_q <= sync_rect_next_i;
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
