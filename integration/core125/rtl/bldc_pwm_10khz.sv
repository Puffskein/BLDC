`timescale 1ns/1ps
`default_nettype none
// Fixed carrier profile. All inputs except reset and Break are in the 100 MHz
// domain. The upstream mailbox holds a complete config stable until valid/ready.
module bldc_pwm_10khz #(
    parameter integer DT_W = 12,
    // Set only when the complete payload is frozen at least one rising
    // edge BEFORE cfg_valid_i and remains frozen through the handshake.
    parameter integer FROZEN_CFG = 0,
    parameter integer LEG_CANCEL = 0
) (
    input  wire clk_motor_i, rst_motor_ni,
    input  wire start_i, stop_i, break_async_i, clear_trip_i,
    input  wire cfg_valid_i,
    output wire cfg_ready_o,
    output reg  cfg_applied_o, cfg_rejected_o,
    input  wire [12:0] rate_code_i,              // K: frequency in 20 kHz units
    input  wire [1:0] align_i,                  // 0 left, 1 right, 2 center
    input  wire [16:0] ccr_u_i, ccr_v_i, ccr_w_i,
    input  wire [DT_W-1:0] dead_ticks_i,
    input  wire sync_rect_i,
    input  wire [5:0] phase_cmd_i,              // U = [1:0], V = [3:2], W = [5:4]
    output wire running_o, trip_o,
    output reg  [15:0] count_o,
    output reg  count_down_o, period_evt_o,
    output wire count_step_o,
    output wire [2:0] pwm_raw_o, hi_drive_o, lo_drive_o,
    output wire release_done_o, // release synchronized; trip may still be latched
    input  wire [2:0] cancel_i  // synchronous cancellation in Core only
);
    localparam [1:0] RIGHT = 2'd1, CENTER = 2'd2;
    localparam [12:0] MODULUS = 13'd5000;
    // Reset / loss of qualified clock also inhibits output. Async assertion,
    // two-clock release, then an explicit clear and a fresh START edge.
    wire safe_n = rst_motor_ni && !break_async_i;
    (* ASYNC_REG = "TRUE" *) reg [1:0] release_q;
    always @(posedge clk_motor_i or negedge safe_n) begin
        if (!safe_n) release_q <= 0;
        else release_q <= {release_q[0], 1'b1};
    end
    wire released_n = release_q[1];
    assign release_done_o = released_n;
    reg armed_q, run_q, previous_start_q, previous_clear_q, configured_q;
    wire start_cfg_ok;
    // Sample even while tripped, including the two release clocks. A CLEAR
    // held across reset/Break or rejected alongside START must not retry.
    // A fresh pulse on the first eligible clock must still be recognized.
    always @(posedge clk_motor_i or negedge rst_motor_ni)
        if (!rst_motor_ni) previous_clear_q <= 1'b1;
        else previous_clear_q <= clear_trip_i;

    always @(posedge clk_motor_i or negedge released_n) begin
        if (!released_n) begin
            armed_q <= 0;
            run_q <= 0;
            previous_start_q <= 1;
        end else begin
            previous_start_q <= start_i;
            // Core keeps its fault stop asserted during a qualified clear.
            if (clear_trip_i && !previous_clear_q && !start_i && !run_q) armed_q <= 1;
            if (stop_i) run_q <= 0;
            else if (armed_q && start_cfg_ok && start_i && !previous_start_q)
                run_q <= 1;
        end
    end
    assign trip_o = !safe_n || !armed_q;
    assign running_o = run_q && !stop_i && !trip_o;

    // Store B = R - (5000-K) as a 14-bit two's complement value.
    // R is the original 0..4999 residue. Thus -2500 <= B <= 4999 and
    // the sign bit alone decides the step. The two increments are unchanged.
    reg [12:0] rate_q, skip_q;
    reg [13:0] biased_q;
    reg [15:0] arr_q;
    reg [1:0] align_q;
    reg [DT_W-1:0] dead_q;
    reg sync_rect_q;
    assign count_step_o = running_o && !biased_q[13];
    wire last_slot = (align_q == RIGHT)  ? (count_o == 0) :
                     (align_q == CENTER) ? (count_down_o && count_o == 1) :
                                           (count_o == arr_q);
    wire frame_end = count_step_o && last_slot;
    // Consume a still-valid transaction with a rejection on STOP or trip so
    // it cannot apply later as a stale request. Reset flushes the interface.
    assign cfg_ready_o = released_n && (stop_i || !run_q || frame_end);
    wire take_cfg = cfg_valid_i && cfg_ready_o;
    wire [15:0] twice_rate = {2'b00, rate_code_i, 1'b0};
    wire [15:0] arr_next = (align_i == CENTER) ? {3'b0, rate_code_i} :
                                                  twice_rate - 16'd1;
    wire [16:0] ccr_limit = (align_i == CENTER) ? {4'b0, rate_code_i} :
                                                  {1'b0, twice_rate};
    wire limits_now = rate_code_i >= 13'd2500 && rate_code_i <= MODULUS &&
                      align_i <= CENTER && ccr_u_i <= ccr_limit &&
                      ccr_v_i <= ccr_limit && ccr_w_i <= ccr_limit &&
                      (!run_q || (align_i == align_q && dead_ticks_i == dead_q &&
                                  sync_rect_i == sync_rect_q));
    wire limits_ok;
    generate if (FROZEN_CFG != 0) begin : g_frozen
        reg limits_q;
        always @(posedge clk_motor_i or negedge rst_motor_ni)
            if (!rst_motor_ni) limits_q <= 0;
            else limits_q <= limits_now;
        assign limits_ok = limits_q;
    end else begin : g_direct
        assign limits_ok = limits_now;
    end endgenerate
    // Core blocks START and other applies while this transaction is
    // pending. STOP and trip still cancel on the actual handshake edge.
    wire cfg_ok = armed_q && !stop_i && limits_ok;
    wire apply = take_cfg && cfg_ok;
    // Once released and stopped, ready is high. A simultaneous START uses
    // this transaction's verdict; a standalone START uses the retained config.
    assign start_cfg_ok = cfg_valid_i ? cfg_ok : configured_q;

    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            configured_q <= 0;
            rate_q <= MODULUS;
            skip_q <= 0;
            arr_q <= 16'd9999;
            align_q <= 0;
            dead_q <= 0;
            sync_rect_q <= 0;
            cfg_applied_o <= 0;
            cfg_rejected_o <= 0;
        end else begin
            cfg_applied_o <= apply;
            cfg_rejected_o <= take_cfg && !cfg_ok;
            if (apply) begin
                configured_q <= 1;
                rate_q <= rate_code_i;
                skip_q <= MODULUS - rate_code_i;
                arr_q <= arr_next;
                align_q <= align_i;
                dead_q <= dead_ticks_i;
                sync_rect_q <= sync_rect_i;
            end
        end
    end

    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            count_o <= 0;
            count_down_o <= 0;
            biased_q <= 0;
            period_evt_o <= 0;
        end else begin
            period_evt_o <= frame_end;
            // An apply can only occur while stopped or at frame_end.
            if (!running_o || frame_end) begin
                biased_q <= apply ? ({1'b0, rate_code_i} - {1'b0, MODULUS}) :
                                    ({1'b0, rate_q} - {1'b0, MODULUS});
                count_down_o <= (apply ? align_i : align_q) == RIGHT;
                count_o <= apply ? ((align_i == RIGHT) ? arr_next : 16'd0) :
                                   ((align_q == RIGHT) ? arr_q : 16'd0);
            end else if (count_step_o) begin
                biased_q <= biased_q - {1'b0, skip_q};
                count_o <= count_down_o ? count_o - 16'd1 : count_o + 16'd1;
                if (align_q == CENTER && count_o == arr_q - 16'd1)
                    count_down_o <= 1;
            end else begin
                biased_q <= biased_q + {1'b0, rate_q};
            end
        end
    end

    wire [2:0] hi_req, lo_req, hi_dead, lo_dead;
    bldc_pwm compare (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni),
        .run_i(running_o), .stop_i(stop_i), .count_i(count_o), .arr_i(arr_q),
        .align_i(align_q), .count_down_i(count_down_o), .cfg_apply_i(apply),
        .ccr_u_next_i(ccr_u_i), .ccr_v_next_i(ccr_v_i), .ccr_w_next_i(ccr_w_i),
        .sync_rect_next_i(sync_rect_i), .phase_cmd_i(phase_cmd_i),
        .pwm_raw_o(pwm_raw_o), .hi_req_o(hi_req), .lo_req_o(lo_req)
    );
    genvar phase;
    for (phase=0; phase<3; phase=phase+1) begin : g_bridge
        bldc_deadtime #(.DT_W(DT_W)) dt (
            .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni),
            .kill_i(!running_o || (LEG_CANCEL != 0 && cancel_i[phase])), .dead_ticks_i(dead_q),
            .hi_req_i(hi_req[phase]), .lo_req_i(lo_req[phase]),
            .hi_drive_o(hi_dead[phase]), .lo_drive_o(lo_dead[phase])
        );
    end
    // Logical 1 means conduct. The board wrapper owns the final HIN/LIN polarity.
    assign hi_drive_o = running_o ? hi_dead : 3'b000;
    assign lo_drive_o = running_o ? lo_dead : 3'b000;
endmodule
`default_nettype wire
