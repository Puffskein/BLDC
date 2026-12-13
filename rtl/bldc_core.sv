`timescale 1ns/1ps
`default_nettype none
// Motor-domain endpoint. All transactions are synchronous to clk_motor_i.
// Keep cfg_data_i frozen through cfg_done_o (same contract as bldc_cdc).
// Defaults are simulation settings, not commissioned power-board limits.
module bldc_core #(
    parameter integer DT_W = 12,
    parameter integer MIN_DEAD_TICKS = 1,
    parameter integer PHASE_TIMEOUT_TICKS = 10000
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
    output reg  [47:0] snap_data_o,
    output wire irq_motor_o,
    output wire [2:0] hi_on_o, lo_on_o
);
    `include "bldc_defs.svh"

    wire reset_n = rst_motor_ni && safe_async_ni;
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [1:0] release_q;
    always @(posedge clk_motor_i or negedge reset_n)
        if (!reset_n) release_q <= 0;
        else release_q <= {release_q[0],1'b1};
    wire rst_n = release_q[1];
    // Wait for the PWM's own release chain, even if break_q clears one
    // cycle earlier. CLEAR has no dependency on the frame-end comparator.
    wire pwm_released;

    // The PWM has its own asynchronous shutdown latch. Also stretch short
    // external pulses for the reason register, even when the clock is stopped.
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [1:0] break_q;
    always @(posedge clk_motor_i or posedge break_async_i)
        if (break_async_i) break_q <= 2'b11;
        else if (!rst_n) break_q <= 0;
        else break_q <= {break_q[0],1'b0};

    wire [12:0] k;
    wire [16:0] ccr_u, ccr_v, ccr_w;
    wire [DT_W-1:0] dead;
    wire [1:0] align_mode;
    wire [15:0] unused_reserved;
    wire sync_rect;
    wire [7:0] mask;
    assign {mask,sync_rect,unused_reserved,align_mode,dead,ccr_w,ccr_v,ccr_u,k} = cfg_data_i;

    wire pwm_ready, pwm_applied, pwm_rejected, running, pwm_trip, period_evt;
    wire [2:0] drive_hi, drive_lo;
    wire hall_changed, sample_valid, code_valid, hall_invalid, hall_evt;
    reg hall_reconfigure_q;
    wire [2:0] hall, hall_next;
    wire [15:0] seq;
    wire hall_update, next_valid;
    wire [15:0] seq_next;
    bldc_hall u_hall (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_n), .hall_async_i(hall_async_i),
        .cfg_apply_i(pwm_applied && hall_reconfigure_q),
        .valid_mask_next_i(mask), .cfg_changed_o(hall_changed),
        .hall_state_o(hall), .hall_sample_valid_o(sample_valid),
        .hall_code_valid_o(code_valid), .hall_update_evt_o(hall_evt),
        .hall_seq_o(seq), .hall_invalid_o(hall_invalid),
        .update_now_o(hall_update), .state_next_o(hall_next), .seq_next_o(seq_next),
        .code_valid_next_o(next_valid)
    );

    // Software chooses the sector. Only permit a permutation of PWM, sink,
    // off. No solid high side, all-PWM or embedded Hall-to-sector table.
    function automatic legal_phase(input [5:0] action);
        reg [1:0] u,v,w;
        begin
            {w,v,u} = action;
            legal_phase = u != 2 && v != 2 && w != 2 && u != v && v != w && u != w;
        end
    endfunction
    reg [5:0] phase_q;
    reg phase_valid_q, configured_q, cfg_pending_q, cfg_wait_q;
    reg [3:0] fault_q;
    reg [6:0] pending_q, enable_q;
    assign cmd_ready_o = rst_n && !cmd_done_o;
    wire cmd_take = cmd_valid_i && cmd_ready_o;
    wire sw_fault = cmd_take && !stop_req_i && cmd_opcode_i == CMD_SW_FAULT && cmd_arg_i == 0;
    wire phase_format = cmd_arg_i[31:25] == 0 && legal_phase(cmd_arg_i[5:0]);
    wire phase_match = next_valid && cmd_arg_i[24:6] == {seq_next,hall_next};

    // A legal change leaves the last action in force for a bounded interval.
    // Further Hall changes cannot extend this deadline. At the deadline the
    // fault has priority over commands. This is not a mechanical stall timer.
    localparam integer AGE_W = PHASE_TIMEOUT_TICKS > 1 ? $clog2(PHASE_TIMEOUT_TICKS+1) : 1;
    reg [AGE_W-1:0] remaining_q;
    wire expired = running && !phase_valid_q && remaining_q <= 1;
    wire hall_fault = (running && !next_valid) || expired;
    wire bad_drive = |(drive_hi & drive_lo);
    wire [3:0] fault_set = {bad_drive,sw_fault,hall_fault,break_q[1]};
    wire [3:0] fault_new = fault_set & ~fault_q;
    wire fault_active = |fault_q || |fault_set;
    wire trip = fault_active || pwm_trip;
    wire stop_pwm = stop_req_i || (|fault_q);
    wire phase_ready = phase_valid_q && !hall_update && next_valid;

    // Register eligibility before the PWM frame boundary logic. The only
    // in-flight payload is still the upstream frozen mailbox. STOP/trip
    // terminates the operation even when the next frame cannot arrive.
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
    wire cancel_cfg = cfg_pending_q && (stop_req_i || fault_active || pwm_trip);
    wire offer_cfg = cfg_pending_q && !cancel_cfg;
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
            end else if (forward_cfg || cancel_cfg) cfg_pending_q <= 0;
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
        else case (cmd_opcode_i)
            CMD_START: begin
                if (cmd_arg_i != 0) cmd_check = RES_INVALID;
                else if (trip) cmd_check = RES_FAULT_ACTIVE;
                else if (running) cmd_check = RES_BAD_STATE;
                else if (cfg_busy) cmd_check = RES_BUSY;
                else if (!configured_q || !next_valid) cmd_check = RES_NOT_READY;
                else if (!phase_ready) cmd_check = RES_STALE_PHASE;
            end
            CMD_SET_PHASE: begin
                if (!phase_format) cmd_check = RES_INVALID;
                else if (trip) cmd_check = RES_FAULT_ACTIVE;
                else if (!running && cfg_busy) cmd_check = RES_BUSY;
                else if ((!running && !configured_q) || !next_valid) cmd_check = RES_NOT_READY;
                else if (!phase_match) cmd_check = RES_STALE_PHASE;
            end
            CMD_CLEAR_IRQ, CMD_SET_IRQ_MASK:
                if (cmd_arg_i[31:16] != 0) cmd_check = RES_INVALID;
            CMD_CLEAR_FAULT: begin
                if (cmd_arg_i[31:4] != 0) cmd_check = RES_INVALID;
                else if (running) cmd_check = RES_BAD_STATE;
                else if (break_q[1] || bad_drive ||
                         (cmd_arg_i[1] && fault_q[1] && !next_valid))
                    cmd_check = RES_FAULT_ACTIVE;
                else if (!pwm_released) cmd_check = RES_NOT_READY;
            end
            CMD_SW_FAULT: if (cmd_arg_i != 0) cmd_check = RES_INVALID;
            default: cmd_check = RES_INVALID;
        endcase
    end
    wire execute = cmd_take && cmd_check == RES_OK;
    wire start_pwm = cmd_take && !stop_req_i && cmd_opcode_i == CMD_START &&
                     cmd_arg_i == 0 && !trip && !running && !cfg_busy && configured_q && phase_ready;
    // Dedicated write enable avoids routing the general command result mux
    // back to the phase deadline counter.
    wire phase_permitted = cmd_take && !stop_req_i && cmd_opcode_i == CMD_SET_PHASE &&
                           phase_format && !trip && next_valid && (running || (!cfg_busy && configured_q));
    wire set_phase = phase_permitted && phase_match;
    wire [3:0] clear_fault = cmd_take && cmd_opcode_i == CMD_CLEAR_FAULT && !stop_req_i &&
                             !running && pwm_released && !break_q[1] && !bad_drive &&
                             cmd_arg_i[31:4] == 0 && !(cmd_arg_i[1] && fault_q[1] && !next_valid)
                             ? cmd_arg_i[3:0] : 0;
    wire [6:0] clear_irq = cmd_take && !stop_req_i && cmd_opcode_i == CMD_CLEAR_IRQ &&
                           cmd_arg_i[31:16] == 0 ? cmd_arg_i[6:0] : 0;
    wire stale = phase_permitted && !phase_match;
    wire [6:0] events = {stale,fault_new,hall_evt,period_evt};
    always @(posedge clk_motor_i or negedge rst_n) begin
        if (!rst_n) begin
            cmd_done_o <= 0;
            cmd_result_o <= RES_NOT_READY;
            stop_ack_o <= 0;
            fault_q <= 0;
            phase_q <= 0;
            phase_valid_q <= 0;
            remaining_q <= 0;
            pending_q <= 0;
            enable_q <= 0;
        end else begin
            cmd_done_o <= cmd_take;
            if (cmd_take) cmd_result_o <= cmd_check;
            // The same STOP edge clears the PWM run bit and all deadtime targets.
            stop_ack_o <= stop_req_i;
            fault_q <= (fault_q & ~clear_fault) | fault_set;
            pending_q <= (pending_q & ~clear_irq) | events;
            if (cmd_take && !stop_req_i && cmd_opcode_i == CMD_SET_IRQ_MASK && cmd_arg_i[31:16] == 0)
                enable_q <= cmd_arg_i[6:0];
            // Any offered configuration while idle revokes a preselected
            // sector. There is no dependency on the PWM frame-end carry.
            if (stop_req_i || trip || (cfg_valid_i && !running)) begin
                phase_q <= 0;
                phase_valid_q <= 0;
                remaining_q <= 0;
            end else if (set_phase) begin
                phase_q <= cmd_arg_i[5:0];
                phase_valid_q <= 1;
                remaining_q <= 0;
            end else if (hall_update && phase_valid_q) begin
                phase_valid_q <= 0;
                if (running) remaining_q <= PHASE_TIMEOUT_TICKS;
                else phase_q <= 0;
            end else if (remaining_q != 0) remaining_q <= remaining_q - 1'b1;
        end
    end

    // Cancel only the changed legs on the accepting edge, even if an old
    // deadtime expires now. Sample the registered new action from E+1 with
    // its own frame's compare values. Unchanged legs keep their history.
    wire [5:0] phase_for_pwm;
    genvar leg;
    for (leg=0; leg<3; leg=leg+1) begin : g_phase_cancel
        wire [1:0] old_action = phase_q[2*leg +: 2];
        wire changing = set_phase && (cmd_arg_i[2*leg +: 2] != old_action);
        assign phase_for_pwm[2*leg +: 2] = changing ? 2'b00 : old_action;
    end
    bldc_pwm_10khz #(.DT_W(DT_W)) u_pwm (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_n),
        .start_i(start_pwm), .stop_i(stop_pwm), .break_async_i(break_async_i),
        .clear_trip_i(clear_fault[0]), .cfg_valid_i(offer_cfg),
        .cfg_ready_o(pwm_ready), .cfg_applied_o(pwm_applied), .cfg_rejected_o(pwm_rejected),
        .rate_code_i(k), .align_i(align_mode), .ccr_u_i(ccr_u), .ccr_v_i(ccr_v), .ccr_w_i(ccr_w),
        .dead_ticks_i(dead), .sync_rect_i(sync_rect), .phase_cmd_i(phase_for_pwm),
        .running_o(running), .trip_o(pwm_trip), .release_done_o(pwm_released), .period_evt_o(period_evt),
        .count_o(), .count_down_o(), .count_step_o(), .pwm_raw_o(),
        .hi_drive_o(drive_hi), .lo_drive_o(drive_lo)
    );
    assign hi_on_o = reset_n && !break_async_i && !(|fault_q) ? drive_hi : 3'b0;
    assign lo_on_o = reset_n && !break_async_i && !(|fault_q) ? drive_lo : 3'b0;
    assign irq_motor_o = |(pending_q & enable_q);

    // Capture the state preceding the accepting edge. No live status appears
    // in the frozen response, even when an IRQ is cleared concurrently.
    assign snap_ready_o = rst_n && !snap_done_o;
    always @(posedge clk_motor_i or negedge rst_n) begin
        if (!rst_n) begin
            snap_done_o <= 0;
            snap_data_o <= 0;
        end else begin
            snap_done_o <= snap_valid_i && snap_ready_o;
            if (snap_valid_i && snap_ready_o)
                snap_data_o <= {9'b0,pending_q,4'b0,fault_q,(pwm_trip || |fault_q),
                                phase_valid_q,running,code_valid,sample_valid,hall,seq};
        end
    end
endmodule
`default_nettype wire
