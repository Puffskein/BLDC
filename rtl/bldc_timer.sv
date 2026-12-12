`timescale 1ns/1ps
`default_nettype none
// Single motor-clock domain. See doc/BLDC_timer逐拍规格.md.
module bldc_timer (
    input  wire        clk_motor_i,
    input  wire        rst_motor_ni,
    input  wire        run_i,
    input  wire        stop_i,
    input  wire        cfg_apply_i,
    input  wire [15:0] psc_next_i,
    input  wire [15:0] arr_next_i,
    input  wire [1:0]  align_next_i,
    output reg  [15:0] count_o,
    output reg         count_down_o,
    output wire        count_step_o,
    output reg         period_evt_o,
    output wire        update_slot_o,
    output reg  [15:0] arr_active_o,
    output reg  [1:0]  align_active_o
);
    localparam [1:0] LEFT = 2'd0, RIGHT = 2'd1, CENTER = 2'd2;
    reg [15:0] psc_active_q, prescale_q;
    reg started_q;
    wire last_slot = (arr_active_o == 0) ||
                     ((align_active_o == LEFT) && (count_o == arr_active_o)) ||
                     ((align_active_o == RIGHT) && (count_o == 0)) ||
                     ((align_active_o == CENTER) && count_down_o && (count_o == 1));
    assign count_step_o = rst_motor_ni && run_i && !stop_i && started_q &&
                          (prescale_q == psc_active_q);
    assign update_slot_o = rst_motor_ni && !stop_i &&
                          (!run_i || !started_q || (count_step_o && last_slot));

    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            psc_active_q <= 0;
            arr_active_o <= 0;
            align_active_o <= LEFT;
            count_o <= 0;
            count_down_o <= 0;
            prescale_q <= 0;
            started_q <= 0;
            period_evt_o <= 0;
        end else if (stop_i) begin
            // STOP cancels all consumers' cfg_apply on this edge.
            count_o <= 0;
            count_down_o <= 0;
            prescale_q <= 0;
            started_q <= 0;
            period_evt_o <= 0;
        end else begin
            period_evt_o <= count_step_o && last_slot;
            if (cfg_apply_i) begin
                // cfg_apply is prevalidated by core; never use old ARR here.
                psc_active_q <= psc_next_i;
                arr_active_o <= arr_next_i;
                align_active_o <= align_next_i;
                count_o <= (align_next_i == RIGHT) ? arr_next_i : 16'd0;
                count_down_o <= (align_next_i == RIGHT);
                prescale_q <= 0;
                started_q <= run_i;
            end else if (!run_i || !started_q) begin
                count_o <= (align_active_o == RIGHT) ? arr_active_o : 16'd0;
                count_down_o <= (align_active_o == RIGHT);
                prescale_q <= 0;
                started_q <= run_i;
            end else if (count_step_o) begin
                prescale_q <= 0;
                if (last_slot) begin
                    count_o <= (align_active_o == RIGHT) ? arr_active_o : 16'd0;
                    count_down_o <= (align_active_o == RIGHT);
                end else if (align_active_o == RIGHT) begin
                    count_o <= count_o - 16'd1;
                end else if (align_active_o == CENTER) begin
                    if (count_down_o) begin
                        count_o <= count_o - 16'd1;
                    end else begin
                        count_o <= count_o + 16'd1;
                        if (count_o == arr_active_o - 16'd1)
                            count_down_o <= 1;
                    end
                end else begin
                    count_o <= count_o + 16'd1;
                end
            end else begin
                prescale_q <= prescale_q + 16'd1;
            end
        end
    end
endmodule
`default_nettype wire
