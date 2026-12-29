`timescale 1ns/1ps
`default_nettype none
// Motor-domain endpoint. All transactions are synchronous to clk_motor_i.
// Keep cfg_data_i frozen through cfg_done_o (same contract as bldc_cdc).
// Defaults are simulation settings, not commissioned power-board limits.
module bldc_core #(
    parameter integer DT_W = 12,
    parameter integer MIN_DEAD_TICKS = 1,
    parameter integer PHASE_TIMEOUT_TICKS = 10000,
    parameter integer TIMEOUT_TICKS = 100000000,
    // Set only when rst_motor_ni already includes safe_async_ni and has
    // synchronous release in the motor domain (the integrated CDC link).
    parameter integer LINK_RESET_SYNCED = 0,
    // Only the integrated register file supplies a validated opcode.
    parameter integer CMD_PRECHECKED = 0,
    parameter integer BLANK_FIRST = 0
) (
    input  wire clk_motor_i, rst_motor_ni, safe_async_ni,
    input  wire [2:0] hall_async_i,
    input  wire break_async_i,
    input  wire cfg_valid_i,
    output wire cfg_ready_o,
    input  wire [90+DT_W:0] cfg_data_i,
    output reg  cfg_done_o,
    output reg  [3:0] cfg_result_o,
    input  wire cmd_valid_i,
    output wire cmd_ready_o,
    input  wire [2:0] cmd_opcode_i,
    input  wire [31:0] cmd_arg_i,
    output reg  cmd_done_o,
    output reg  [3:0] cmd_result_o,
    input  wire stop_req_i,
    output reg  stop_ack_o,
    input  wire snap_valid_i,
    output wire snap_ready_o,
    output reg  snap_done_o,
    output reg  [81:0] snap_data_o,
    output wire irq_motor_o,
    output wire [2:0] hi_on_o, lo_on_o,
    output wire adc_run_o, adc_period_o,
    output reg drive_mode_o,
    output wire drive_permit_o,
    output wire [20:0] capture_hall_o,
    output wire [6:0] capture_drive_o
);
    `include "bldc_defs.svh"

    wire reset_n = rst_motor_ni && safe_async_ni;
    wire rst_n;
    generate if (LINK_RESET_SYNCED != 0) begin : g_link_reset
        // Raw safety stays at the output gate. Reuse the link's release
        // chain instead of adding a second reset tree with the same sources.
        assign rst_n = rst_motor_ni;
    end else begin : g_standalone_reset
        (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [1:0] release_q;
        always @(posedge clk_motor_i or negedge reset_n)
            if (!reset_n) release_q <= 0;
            else release_q <= {release_q[0],1'b1};
        assign rst_n = release_q[1];
    end endgenerate
    // Only motor-domain status may feed arbitration and fault handling.
    // The six asynchronously gated PWM outputs are never read back here.
    wire pwm_released, break_sync, bad_drive;

    wire [12:0] k;
    wire [16:0] ccr_u, ccr_v, ccr_w;
    wire [DT_W-1:0] dead;
    wire [1:0] align_mode;
    wire [15:0] filter_ticks;
    wire sync_rect;
    wire [7:0] mask;
    assign {mask,sync_rect,filter_ticks,align_mode,dead,ccr_w,ccr_v,ccr_u,k} = cfg_data_i;

    wire pwm_ready, pwm_applied, pwm_rejected, running, pwm_trip, period_evt;
    wire [2:0] drive_hi, drive_lo;
    wire hall_changed, sample_valid, code_valid, hall_invalid, hall_evt;
    reg hall_reconfigure_q;
    wire [2:0] hall;
    wire [15:0] seq;
    wire hall_update, valid_after_edge;
    wire rearm = pwm_applied && hall_reconfigure_q;
    bldc_hall #(.CFG_PRECHECKED(1)) u_hall (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_n), .hall_async_i(hall_async_i),
        .cfg_apply_i(rearm), .filter_ticks_next_i(filter_ticks),
        .valid_mask_next_i(mask), .cfg_changed_o(hall_changed),
        .hall_state_o(hall), .hall_sample_valid_o(sample_valid),
        .hall_code_valid_o(code_valid), .hall_update_evt_o(hall_evt),
        .hall_seq_o(seq), .hall_invalid_o(hall_invalid),
        .hall_change_now_o(hall_update), .candidate_valid_o(),
        .valid_after_edge_o(valid_after_edge)
    );
    wire [31:0] ticks;
    wire speed_valid, speed_timeout;
    bldc_speed #(.TIMEOUT_TICKS(TIMEOUT_TICKS)) u_speed (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_n), .clear_i(rearm),
        .hall_update_evt_i(hall_evt), .hall_code_valid_i(code_valid),
        .period_ticks_o(ticks), .valid_o(speed_valid), .timeout_o(speed_timeout)
    );

    reg [5:0] phase_q;
    reg phase_valid_q, configured_q, cfg_pending_q, cfg_wait_q;
    // Motor-clock observation only. The live Hall epoch is independent
    // of CPU snapshot requests, which may arrive after a trip.
    assign capture_hall_o = {phase_valid_q, sample_valid && code_valid, hall, seq};
    reg [3:0] fault_q;
    reg [6:0] enable_q;
    wire [15:0] pending_q;
    assign cmd_ready_o = rst_n && !cmd_done_o;
    wire cmd_take = cmd_valid_i && cmd_ready_o;
    // No extra execution cycle. An untrusted standalone source still goes
    // through the same full-width format check as the O13 register file.
    wire [2:0] op = CMD_PRECHECKED ? cmd_opcode_i : checked_opcode(cmd_opcode_i,cmd_arg_i);
    wire cmd_fire = cmd_take && !stop_req_i;
    wire sw_fault = cmd_fire && op == CMD_SW_FAULT;
    // Never accept a guessed future sector on the edge that publishes it.
    wire phase_match = !hall_update && cmd_arg_i[24:6] == {seq,hall};

    // A confirmed change blanks all legs. Keep the carrier running while
    // firmware selects a new sector. Only the first change opens the window.
    // Further Hall changes cannot extend this deadline. At the deadline the
    // fault has priority over commands. This is not a mechanical stall timer.
    localparam integer AGE_W = PHASE_TIMEOUT_TICKS > 1 ? $clog2(PHASE_TIMEOUT_TICKS+1) : 1;
    reg [AGE_W-1:0] remaining_q;
    // running = pwm_run_state && !stop_pwm && !pwm_trip. Compute the
    // unmasked terms once, without feeding fault_q back through running.
    // STOP and trip still suppress new Hall faults on this very edge.
    wire pwm_run_state;
    wire stop_pwm = stop_req_i || (|fault_q);
    (* syn_keep = 1 *) wire run_deadline;
    (* syn_keep = 1 *) wire run_hall_veto;
    assign run_deadline = pwm_run_state && !phase_valid_q && (remaining_q <= 1);
    assign run_hall_veto = (pwm_run_state && !valid_after_edge) || run_deadline;
    wire expired = run_deadline && !stop_pwm && !pwm_trip;
    wire hall_fault = run_hall_veto && !stop_pwm && !pwm_trip;
    wire [3:0] fault_set = {bad_drive,sw_fault,hall_fault,break_sync};
    wire [3:0] fault_new = fault_set & ~fault_q;
    wire fault_active = |fault_q || |fault_set;
    wire trip = fault_active || pwm_trip;
    wire phase_ready = phase_valid_q && !hall_update && code_valid;

    // The upstream receiver keeps the word stable through completion.
    // A local STOP/trip cancels a pending update. Once forwarded, report
    // the actual PWM verdict even if the fast output gate has since closed.
    reg [3:0] cfg_check;
    always @* begin
        if (stop_req_i || fault_active) cfg_check = RES_ABORTED;
        else if (pwm_trip) cfg_check = RES_NOT_READY;
        else if (mask == 0) cfg_check = RES_INVALID;
        else if (running && hall_changed) cfg_check = RES_BAD_STATE;
        else if (dead < MIN_DEAD_TICKS) cfg_check = RES_LIMIT;
        else cfg_check = RES_OK;
    end
    assign cfg_ready_o = rst_n && !cfg_pending_q && !cfg_wait_q && !cfg_done_o;
    wire cfg_take = cfg_valid_i && cfg_ready_o;
    // The current Hall decision and the non-Hall permits meet only at
    // offer_cfg. No extra cycle is allowed at the live PWM frame boundary.
    (* syn_keep = 1 *) wire cfg_base_ok;
    assign cfg_base_ok = cfg_pending_q && !stop_pwm && !pwm_trip && !bad_drive && !sw_fault;
    (* syn_keep = 1 *) wire offer_cfg;
    assign offer_cfg = cfg_base_ok && !run_hall_veto;
    wire cancel_cfg = cfg_pending_q && !offer_cfg;
    wire forward_cfg = offer_cfg && pwm_ready;
    wire cfg_busy = cfg_valid_i || cfg_pending_q || cfg_wait_q;
    always @(posedge clk_motor_i or negedge rst_n) begin
        if (!rst_n) begin
            cfg_pending_q <= 0;
            cfg_wait_q <= 0;
            hall_reconfigure_q <= 0;
            configured_q <= 0;
            cfg_done_o <= 0;
            cfg_result_o <= RES_NOT_READY;
        end else begin
            cfg_wait_q <= forward_cfg;
            if (cfg_take) begin
                cfg_pending_q <= cfg_check == RES_OK;
                hall_reconfigure_q <= hall_changed;
            end else if (pwm_ready || cancel_cfg) cfg_pending_q <= 0;
            cfg_done_o <= (cfg_take && cfg_check != RES_OK) || cancel_cfg || cfg_wait_q;
            if (cancel_cfg) cfg_result_o <= RES_ABORTED;
            else if (cfg_take && cfg_check != RES_OK) cfg_result_o <= cfg_check;
            else if (cfg_wait_q)
                cfg_result_o <= pwm_applied && !pwm_rejected ? RES_OK : RES_INVALID;
            // A rejected update leaves the live waveform unchanged. A fresh
            // start must first have a successful configuration.
            if (cfg_take) configured_q <= 0;
            else if (cfg_wait_q) configured_q <= pwm_applied && !pwm_rejected;
        end
    end

    reg [3:0] cmd_check;
    always @* begin
        cmd_check = RES_OK;
        if (stop_req_i) cmd_check = RES_ABORTED;
        else case (op)
            CMD_START: begin
                if (trip) cmd_check = RES_FAULT_ACTIVE;
                else if (running) cmd_check = RES_BAD_STATE;
                else if (cfg_busy) cmd_check = RES_BUSY;
                else if (!configured_q || !code_valid) cmd_check = RES_NOT_READY;
                else if (!phase_ready) cmd_check = RES_STALE_PHASE;
            end
            CMD_SET_PHASE: begin
                if (trip) cmd_check = RES_FAULT_ACTIVE;
                else if (!running && cfg_busy) cmd_check = RES_BUSY;
                else if ((!running && !configured_q) || !code_valid) cmd_check = RES_NOT_READY;
                else if (!phase_match) cmd_check = RES_STALE_PHASE;
            end
            CMD_CLEAR_IRQ, CMD_SET_IRQ_MASK, CMD_SW_FAULT: cmd_check = RES_OK;
            CMD_CLEAR_FAULT: begin
                if (running) cmd_check = RES_BAD_STATE;
                else if (break_sync || bad_drive ||
                         (cmd_arg_i[1] && fault_q[1] && !valid_after_edge))
                    cmd_check = RES_FAULT_ACTIVE;
                else if (!pwm_released) cmd_check = RES_NOT_READY;
            end
            default: cmd_check = RES_INVALID;
        endcase
    end
    wire start_pwm = cmd_fire && op == CMD_START &&
                     !trip && !running && !cfg_busy && configured_q && phase_ready;
    // Sample the private start tag exactly once, on an accepted START.
    // The register file denies raw CMD=START. Only the guarded drive
    // transaction can set bit 0, which shares the existing command CDC.
    // Ordinary command arguments and DRYRUN cannot change this latch.
    always @(posedge clk_motor_i or negedge rst_n)
        if (!rst_n) drive_mode_o <= 0;
        else if (stop_req_i || trip) drive_mode_o <= 0;
        else if (start_pwm) drive_mode_o <= (CMD_PRECHECKED != 0) && cmd_arg_i[0];
        else if (!running) drive_mode_o <= 0;
    // Dedicated write enable avoids routing the general command result mux
    // back to the phase deadline counter.
    wire phase_permitted = cmd_fire && op == CMD_SET_PHASE &&
                           !trip && code_valid && (running || (!cfg_busy && configured_q));
    // A matching sector implies !hall_update and code_valid. Thus the
    // only Hall fault still possible here is expiry. SET_PHASE and
    // SW_FAULT cannot share an opcode. Preserve the full stale/event path.
    wire phase_guard = !pwm_trip && !(|fault_q) && !break_sync && !bad_drive && !expired;
    wire set_phase = cmd_fire && op == CMD_SET_PHASE &&
                     phase_guard && code_valid &&
                     (running || (!cfg_busy && configured_q)) && phase_match;
    wire [3:0] clear_fault = cmd_fire && op == CMD_CLEAR_FAULT &&
                             !running && pwm_released && !break_sync && !bad_drive &&
                             !(cmd_arg_i[1] && fault_q[1] && !valid_after_edge)
                             ? cmd_arg_i[3:0] : 0;
    wire stale = phase_permitted && !phase_match;
    wire snap_take = snap_valid_i && snap_ready_o;
    // The event bit is sticky. Remember any Hall publication not represented
    // by the last snapshot, even through a complete wrap of the sequence.
    reg hall_unseen_q;
    reg [3:0] fault_event_q;
    always @(posedge clk_motor_i or negedge rst_n) begin
        if (!rst_n) begin
            hall_unseen_q <= 0;
            fault_event_q <= 0;
        end else begin
            if (hall_evt) hall_unseen_q <= 1;
            else if (snap_take) hall_unseen_q <= 0;
            fault_event_q <= fault_new;
        end
    end
    // The format was checked at acceptance. W1C has no other state
    // condition; do not feed the general result mux back to the IRQ.
    wire [6:0] clear_irq = cmd_fire && op == CMD_CLEAR_IRQ ?
        (cmd_arg_i[6:0] & {5'b11111, !hall_unseen_q && !hall_update, 1'b1}) : 0;
    wire [15:0] events = {9'b0,stale,fault_event_q,hall_evt,period_evt};
    bldc_irq u_irq (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_n),
        .event_set_i(events), .enable_i({9'b0,enable_q}), .clear_i({9'b0,clear_irq}),
        .pending_o(pending_q), .irq_o(irq_motor_o)
    );
    always @(posedge clk_motor_i or negedge rst_n) begin
        if (!rst_n) begin
            cmd_done_o <= 0;
            cmd_result_o <= RES_NOT_READY;
            stop_ack_o <= 0;
            fault_q <= 0;
            phase_q <= 0;
            phase_valid_q <= 0;
            enable_q <= 0;
        end else begin
            cmd_done_o <= cmd_take;
            if (cmd_take) cmd_result_o <= cmd_check;
            // The same STOP edge clears the PWM run bit and all deadtime targets.
            stop_ack_o <= stop_req_i;
            fault_q <= (fault_q & ~clear_fault) | fault_set;
            if (cmd_fire && op == CMD_SET_IRQ_MASK)
                enable_q <= cmd_arg_i[6:0];
            // Any offered configuration while idle revokes a preselected
            // sector. There is no dependency on the PWM frame-end carry.
            // hall_update always rejects phase_match. If no update,
            // validity is code_valid, so no candidate-mask lookup is needed.
            if (stop_req_i || hall_update || !phase_guard || sw_fault ||
                (running && !code_valid) || (cfg_valid_i && !running)) begin
                phase_q <= 0;
                phase_valid_q <= 0;
            end else if (set_phase) begin
                phase_q <= cmd_arg_i[5:0];
                phase_valid_q <= 1;
            end
        end
    end

    // Preload while the old sector is valid. On its loss this counter
    // already contains the full grace interval. Only the first loss starts
    // counting down. The value is ignored whenever stopped or phase-valid.
    always @(posedge clk_motor_i or negedge rst_n) begin
        if (!rst_n) remaining_q <= 0;
        else if (!running) remaining_q <= 0;
        else if (phase_valid_q) remaining_q <= PHASE_TIMEOUT_TICKS;
        else if (remaining_q != 0) remaining_q <= remaining_q - 1'b1;
    end

    // Cancel only the changed legs on the accepting edge, even if an old
    // deadtime expires now. Sample the registered new action from E+1 with
    // its own frame's compare values. Unchanged legs keep their history.
    wire [2:0] cancel_leg;
    genvar leg;
    for (leg=0; leg<3; leg=leg+1) begin : g_phase_cancel
        wire [1:0] old_action = phase_q[2*leg +: 2];
        wire changing = set_phase && (cmd_arg_i[2*leg +: 2] != old_action);
        assign cancel_leg[leg] = changing || hall_update;
    end
    // cfg_pending_q guarantees a full cycle for PWM limit checks.
    assign adc_run_o = pwm_run_state;
    assign adc_period_o = period_evt;
    wire fast_permit;
    // The hardware BREAK latch masks short S2 pulses, even while the
    // synchronized fault register and its software readback are pending.
    assign drive_permit_o = drive_mode_o && fast_permit && safe_async_ni;
    bldc_pwm_10khz #(.DT_W(DT_W), .FROZEN_CFG(1), .LEG_CANCEL(1), .BLANK_FIRST(BLANK_FIRST)) u_pwm (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_n),
        .start_i(start_pwm), .stop_i(stop_pwm), .break_async_i(break_async_i),
        .clear_trip_i(clear_fault[0]), .cfg_valid_i(offer_cfg),
        .cfg_ready_o(pwm_ready), .cfg_applied_o(pwm_applied), .cfg_rejected_o(pwm_rejected),
        .rate_code_i(k), .align_i(align_mode), .ccr_u_i(ccr_u), .ccr_v_i(ccr_v), .ccr_w_i(ccr_w),
        .dead_ticks_i(dead), .sync_rect_i(sync_rect), .phase_cmd_i(phase_q), .cancel_i(cancel_leg),
        .running_o(running), .run_state_o(pwm_run_state), .trip_o(pwm_trip), .release_done_o(pwm_released), .period_evt_o(period_evt),
        .break_sync_o(break_sync), .bad_drive_o(bad_drive), .fast_permit_o(fast_permit),
        .count_o(), .count_down_o(), .count_step_o(), .pwm_raw_o(),
        .hi_drive_o(drive_hi), .lo_drive_o(drive_lo)
    );
    // PWM already gates both sides asynchronously on Break.
    wire permit = reset_n && !(|fault_q) && phase_valid_q && code_valid;
    assign hi_on_o = permit ? drive_hi : 3'b0;
    assign lo_on_o = permit ? drive_lo : 3'b0;

    // Observe motor-side commands BEFORE the final raw safety override.
    // That override still acts directly on both the six outputs and grant.
    // The PWM already includes rst_n (async assert, local release), BREAK,
    // dead time and blanking. Never clock the system reset counter into
    // the diagnostic data input via safe_async_ni.
    wire observe_leg = !(|fault_q) && phase_valid_q && code_valid;
    assign capture_drive_o = {drive_mode_o && fast_permit,
                              observe_leg ? drive_lo : 3'b000,
                              observe_leg ? drive_hi : 3'b000};

    // The speed/IRQ stages consume the registered Hall update. Delay the
    // entire state word by one edge so the four bus words describe one epoch.
    // A simultaneous request and W1C reads pending before W1C.
    reg [27:0] state_q;
    assign snap_ready_o = rst_n && !snap_done_o;
    always @(posedge clk_motor_i or negedge rst_n) begin
        if (!rst_n) begin
            state_q <= 0;
            snap_done_o <= 0;
            snap_data_o <= 0;
        end else begin
            state_q <= {fault_q,(pwm_trip || |fault_q),phase_valid_q,running,
                        code_valid,sample_valid,hall,seq};
            if (rearm) state_q[20:19] <= 0;
            snap_done_o <= snap_take;
            if (snap_take)
                snap_data_o <= {speed_timeout,speed_valid,ticks,pending_q,4'b0,state_q};
        end
    end
endmodule
`default_nettype wire
