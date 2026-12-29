`timescale 1ns/1ps
`default_nettype none
// Fixed carrier profile. All inputs except reset and Break are in the 100 MHz
// domain. The upstream mailbox holds a complete config stable until valid/ready.
module bldc_pwm_10khz #(
    parameter integer DT_W = 12,
    // Set only when the complete payload is frozen at least one rising
    // edge BEFORE cfg_valid_i and remains frozen through the handshake.
    parameter integer FROZEN_CFG = 0,
    parameter integer LEG_CANCEL = 0,
    parameter integer BLANK_FIRST = 0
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
    input  wire [2:0] cancel_i, // synchronous cancellation in Core only
    output wire break_sync_o, bad_drive_o,
    // For the Core commit veto only. This bit MUST NOT enable a bridge.
    output wire run_state_o,
    // Final electrical enable only. Do not feed the fast path back to control.
    output wire fast_permit_o
);
    localparam [1:0] RIGHT = 2'd1, CENTER = 2'd2;
    localparam [12:0] MODULUS = 13'd5000;
    // Fast path. Even a pulse between edges or during clock stoppage
    // holds the output gate closed. Only the release of this capture is
    // synchronous. Its assertion must never enter ordinary control logic.
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [1:0] break_capture_q;
    always @(posedge clk_motor_i or posedge break_async_i) begin
        if (break_async_i) break_capture_q <= 2'b11;
        else if (!rst_motor_ni) break_capture_q <= 0;
        else break_capture_q <= {break_capture_q[0],1'b0};
    end

    // Slow path. Synchronize the stretched level in BOTH directions before
    // it affects the timer, configuration, status, phase or IRQ machinery.
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg break_meta_q, break_sync_q;
    reg [1:0] startup_q;
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            break_meta_q <= 0;
            break_sync_q <= 0;
            startup_q <= 0;
        end else begin
            break_meta_q <= break_capture_q[1];
            break_sync_q <= break_meta_q;
            startup_q <= {startup_q[0],1'b1};
        end
    end
    assign break_sync_o = break_sync_q;
    assign release_done_o = startup_q[1] && !break_sync_q;
    reg armed_q, run_q, previous_start_q, previous_clear_q, configured_q;
    wire start_cfg_ok;
    wire arm_pulse = release_done_o && clear_trip_i && !previous_clear_q &&
                     !start_i && !run_q;
    // This dedicated latch alone has the asynchronous Break inhibit.
    // Its output is used ONLY at the six final drive gates. A CLEAR during
    // capture cannot re-arm it, even before the synchronous fault arrives.
    wire fast_reset_n = rst_motor_ni && !break_capture_q[1];
    (* syn_preserve = 1 *) reg fast_armed_q;
    always @(posedge clk_motor_i or negedge fast_reset_n)
        if (!fast_reset_n) fast_armed_q <= 0;
        else if (arm_pulse) fast_armed_q <= 1;

    // Sample even while tripped, including the two release clocks. A CLEAR
    // held across reset/Break or rejected alongside START must not retry.
    // A fresh pulse on the first eligible clock must still be recognized.
    always @(posedge clk_motor_i or negedge rst_motor_ni)
        if (!rst_motor_ni) previous_clear_q <= 1'b1;
        else previous_clear_q <= clear_trip_i;

    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            armed_q <= 0;
            run_q <= 0;
            previous_start_q <= 1;
        end else if (!release_done_o) begin
            armed_q <= 0;
            run_q <= 0;
            previous_start_q <= 1;
        end else begin
            previous_start_q <= start_i;
            // Core keeps its fault stop asserted during a qualified clear.
            if (arm_pulse) armed_q <= 1;
            if (stop_i) run_q <= 0;
            else if (armed_q && start_cfg_ok && start_i && !previous_start_q)
                run_q <= 1;
        end
    end
    // These status signals describe local control, which intentionally
    // trails the immediate electrical inhibit by the synchronization delay.
    assign trip_o = break_sync_q || !armed_q;
    assign run_state_o = run_q;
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
    // On the step entering the final slot, remember that the NEXT step
    // ends the frame. A skipped tick must retain this flag. Every accepted
    // profile starts at a non-final slot (K >= 2500), including right mode.
    // STOP/trip still inhibit the step. Live fault and Hall vetoes still
    // decide apply at the boundary, never one cycle before it.
    reg last_slot_q;
    wire penultimate = align_q == RIGHT ? count_o == 16'd1 :
                       align_q == CENTER ? count_down_o && count_o == 16'd2 :
                                           count_o == arr_q - 16'd1;
    wire frame_end = count_step_o && last_slot_q;
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) last_slot_q <= 0;
        else if (!running_o) last_slot_q <= 0;
        else if (count_step_o) last_slot_q <= penultimate;
    end
    // Consume a still-valid transaction with a rejection on STOP or trip so
    // it cannot apply later as a stale request. Reset flushes the interface.
    assign cfg_ready_o = release_done_o && (stop_i || !run_q || frame_end);
    wire take_cfg = cfg_valid_i && cfg_ready_o;
    wire [15:0] twice_rate = {2'b00, rate_code_i, 1'b0};
    wire [15:0] arr_next = (align_i == CENTER) ? {3'b0, rate_code_i} :
                                                  twice_rate - 16'd1;
    // Compare in parallel for edge and center alignment. Keep the mode
    // selector out of the carry chains. Do not alter the mailbox or sample edge.
    wire [16:0] edge_limit = {1'b0,twice_rate};
    wire [16:0] center_limit = {4'b0,rate_code_i};
    wire edge_ok = ccr_u_i <= edge_limit && ccr_v_i <= edge_limit && ccr_w_i <= edge_limit;
    wire center_ok = ccr_u_i <= center_limit && ccr_v_i <= center_limit && ccr_w_i <= center_limit;
    wire limits_now = rate_code_i >= 13'd2500 && rate_code_i <= MODULUS &&
                      align_i <= CENTER && (align_i == CENTER ? center_ok : edge_ok) &&
                      (!run_q || (align_i == align_q && dead_ticks_i == dead_q &&
                                  sync_rect_i == sync_rect_q));
    // Duplicate the early, registered legality bit, never the payload.
    // Bank order: K, skip, ARR, mode/deadtime, CCR_U, CCR_V, CCR_W.
    wire [6:0] bank_limits;
    wire limits_ok;
    generate if (FROZEN_CFG != 0) begin : g_frozen
        reg limits_q;
        (* syn_preserve = 1 *) reg [6:0] bank_limits_q;
        always @(posedge clk_motor_i or negedge rst_motor_ni)
            if (!rst_motor_ni) bank_limits_q <= 7'b0;
            else bank_limits_q <= {7{limits_now}};
        assign bank_limits = bank_limits_q;
        always @(posedge clk_motor_i or negedge rst_motor_ni)
            if (!rst_motor_ni) limits_q <= 0;
            else limits_q <= limits_now;
        assign limits_ok = limits_q;
    end else begin : g_direct
        assign limits_ok = limits_now;
        assign bank_limits = {7{limits_now}};
    end endgenerate
    // Core blocks START and other applies while this transaction is
    // pending. STOP and trip still cancel on the actual handshake edge.
    wire cfg_ok = armed_q && !stop_i && limits_ok;
    wire apply = take_cfg && cfg_ok;
    // Under the live write guard a frame ends exactly on this final
    // non-skipped slot. Avoid routing running_o through the bank CEs.
    // The upstream valid still contains the same-edge fault/STOP veto.
    wire write_window = release_done_o && armed_q && !stop_i &&
                        (!run_q || (last_slot_q && !biased_q[13]));
    (* syn_keep = 1 *) wire [6:0] bank_apply;
    assign bank_apply = bank_limits & {7{cfg_valid_i && write_window}};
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
            if (apply) configured_q <= 1;
            if (bank_apply[0]) rate_q <= rate_code_i;
            if (bank_apply[1]) skip_q <= MODULUS - rate_code_i;
            if (bank_apply[2]) arr_q <= arr_next;
            if (bank_apply[3]) begin
                align_q <= align_i;
                dead_q <= dead_ticks_i;
                sync_rect_q <= sync_rect_i;
            end
        end
    end

    // Form two next states independently. The live commit verdict is
    // only a final select. Neither path anticipates a grant or a Hall veto.
    wire incoming_down = align_i == RIGHT;
    wire [15:0] incoming_count = incoming_down ? arr_next : 16'd0;
    wire [13:0] incoming_bias = {1'b0, rate_code_i} - {1'b0, MODULUS};
    wire [30:0] proposed;
    wire [1:0] reload_limits;
    generate if (FROZEN_CFG != 0) begin : g_preload
        // Same sample edge and payload contract as g_frozen.limits_q.
        // No enable from cfg_valid_i: its first edge may already commit.
        reg [30:0] proposed_q;
        (* syn_preserve = 1 *) reg [1:0] legal_q;
        always @(posedge clk_motor_i or negedge rst_motor_ni) begin
            if (!rst_motor_ni) begin
                proposed_q <= 0;
                legal_q <= 0;
            end else begin
                proposed_q <= {incoming_down, incoming_count, incoming_bias};
                legal_q <= {2{limits_now}};
            end
        end
        assign proposed = proposed_q;
        assign reload_limits = legal_q;
    end else begin : g_immediate
        // Standalone mode still allows a same-edge parameter change.
        assign proposed = {incoming_down, incoming_count, incoming_bias};
        assign reload_limits = {2{limits_now}};
    end endgenerate

    // In parallel compute the exact H state for no commit (including
    // rejected or cancelled writes, stopped reload, skip and frame wrap).
    wire reload_window = !running_o || frame_end;
    wire old_down = align_q == RIGHT;
    wire [15:0] old_count = old_down ? arr_q : 16'd0;
    wire [13:0] old_bias = {1'b0, rate_q} - {1'b0, MODULUS};
    wire [15:0] step_count = count_down_o ? count_o - 16'd1 : count_o + 16'd1;
    wire turn_down = count_step_o && align_q == CENTER && count_o == arr_q - 16'd1;
    (* syn_keep = 1 *) wire [15:0] retained_count;
    (* syn_keep = 1 *) wire [13:0] retained_bias;
    (* syn_keep = 1 *) wire retained_down;
    assign retained_count = reload_window ? old_count :
                            count_step_o ? step_count : count_o;
    assign retained_down = reload_window ? old_down : (count_down_o || turn_down);
    assign retained_bias = reload_window ? old_bias :
                           count_step_o ? biased_q - {1'b0,skip_q} :
                                          biased_q + {1'b0,rate_q};
    // One local copy per group, both equal to apply. write_window already
    // enforces frame alignment, release_done, armed and the live STOP veto.
    (* syn_keep = 1 *) wire [1:0] reload_select;
    assign reload_select = reload_limits & {2{cfg_valid_i && write_window}};
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            count_o <= 0;
            count_down_o <= 0;
            biased_q <= 0;
            period_evt_o <= 0;
        end else begin
            period_evt_o <= frame_end;
            count_o <= reload_select[0] ? proposed[29:14] : retained_count;
            count_down_o <= reload_select[0] ? proposed[30] : retained_down;
            biased_q <= reload_select[1] ? proposed[13:0] : retained_bias;
        end
    end

    wire [2:0] hi_req, lo_req, hi_dead, lo_dead;
    bldc_pwm #(.POSITIVE_ARR(1), .BANKED_CCR(1)) compare (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni),
        .run_i(running_o), .stop_i(stop_i), .count_i(count_o), .arr_i(arr_q),
        .align_i(align_q), .count_down_i(count_down_o), .cfg_apply_i(bank_apply[3]),
        .ccr_apply_i(bank_apply[6:4]),
        .ccr_u_next_i(ccr_u_i), .ccr_v_next_i(ccr_v_i), .ccr_w_next_i(ccr_w_i),
        .sync_rect_next_i(sync_rect_i), .phase_cmd_i(phase_cmd_i),
        .pwm_raw_o(pwm_raw_o), .hi_req_o(hi_req), .lo_req_o(lo_req)
    );
    // On START the trigger train is rephased. Keep all deadtime targets
    // cleared until the first wrap. The next frame pays full deadtime.
    reg frame_primed_q;
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) frame_primed_q <= 0;
        else if (!run_q) frame_primed_q <= 0;
        else if (frame_end) frame_primed_q <= 1;
    end
    wire blank = (BLANK_FIRST != 0) && !frame_primed_q;
    genvar phase;
    for (phase=0; phase<3; phase=phase+1) begin : g_bridge
        bldc_deadtime #(.DT_W(DT_W)) dt (
            .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni),
            .kill_i(!running_o || blank || (LEG_CANCEL != 0 && cancel_i[phase])), .dead_ticks_i(dead_q),
            .hi_req_i(hi_req[phase]), .lo_req_i(lo_req[phase]),
            .hi_drive_o(hi_dead[phase]), .lo_drive_o(lo_dead[phase])
        );
    end
    // Logical 1 means conduct. The board wrapper owns the final HIN/LIN polarity.
    // Check the synchronous deadtime outputs before the asynchronous gate.
    assign bad_drive_o = |(hi_dead & lo_dead);
    wire output_enable = rst_motor_ni && !break_async_i && fast_armed_q && running_o;
    assign fast_permit_o = output_enable;
    assign hi_drive_o = output_enable ? hi_dead : 3'b000;
    assign lo_drive_o = output_enable ? lo_dead : 3'b000;
endmodule
`default_nettype wire
