`timescale 1ns/1ps
`default_nettype none
// Motor domain. The mask defines legal *codes*. Order, direction and the
// electrical mapping of a particular motor belong to the firmware.
module bldc_hall #(
    // In Core the mailbox comparator decision is registered before apply.
    // The standalone mode also accepts unchanged writes directly.
    parameter integer CFG_PRECHECKED = 0
) (
    input  wire        clk_motor_i,
    input  wire        rst_motor_ni,
    input  wire [2:0]  hall_async_i,
    input  wire        cfg_apply_i,
    input  wire [15:0] filter_ticks_next_i,
    input  wire [7:0]  valid_mask_next_i,
    output reg  [2:0]  hall_state_o,
    output reg         hall_sample_valid_o,
    output wire        hall_code_valid_o,
    output reg         hall_update_evt_o,
    output reg  [15:0] hall_seq_o,
    output wire        hall_invalid_o,
    output wire        hall_change_now_o,
    output wire        cfg_changed_o,
    output wire        candidate_valid_o,
    // Validity for the Core's decision on THIS edge, before any rearm.
    output wire        valid_after_edge_o
);
    // No functional fanout from the first stage. Qualify only a whole
    // synchronized word, never three independently filtered edges.
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [2:0] hall_meta_q, hall_sync_q;
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            hall_meta_q <= 3'b0;
            hall_sync_q <= 3'b0;
        end else begin
            hall_meta_q <= hall_async_i;
            hall_sync_q <= hall_meta_q;
        end
    end

    reg configured_q;
    reg [1:0] filled_q;
    reg [15:0] filter_ticks_q, consecutive_q, threshold_q;
    reg [7:0] valid_mask_q;
    reg bypass_q, enough_q;
    reg valid_q;
    reg [2:0] candidate_q;
    // These bits describe exactly the sample held in candidate_q.
    reg candidate_valid_q, candidate_changed_q;
    assign cfg_changed_o = !configured_q ||
        filter_ticks_next_i != filter_ticks_q || valid_mask_next_i != valid_mask_q;
    wire reconfigure = cfg_apply_i && (CFG_PRECHECKED != 0 || cfg_changed_o);
    // Keep the raw lookup observable even between confirmations.
    assign candidate_valid_o = valid_mask_q[hall_sync_q];
    wire different_now = !hall_sample_valid_o || hall_sync_q != hall_state_o;
    wire candidate_matches = hall_sync_q == candidate_q;

    // For N >= 2 the last sample must still match the saved candidate.
    // N = 0 or 1 has no previous sample to rely on. Bypass both caches.
    wire ready = rst_motor_ni && filled_q[1] && !reconfigure;
    wire accept_direct = ready && bypass_q;
    wire accept_filtered = ready && !bypass_q && enough_q && candidate_matches;
    assign hall_change_now_o = (accept_direct && different_now) ||
                               (accept_filtered && candidate_changed_q);

    // A stable repeat has the same validity as the published code: the
    // mask cannot change without a rearm. This lets the fault path select
    // validity in parallel with change detection, without a change -> mux
    // dependency. During rearm the old validity applies at this edge.
    assign valid_after_edge_o = accept_direct   ? candidate_valid_o :
                                accept_filtered ? candidate_valid_q : valid_q;
    assign hall_code_valid_o = valid_q;
    assign hall_invalid_o = hall_sample_valid_o && !valid_q;

    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            configured_q <= 1'b0;
            filter_ticks_q <= 16'b0;
            threshold_q <= 0;
            bypass_q <= 0;
            enough_q <= 0;
            valid_q <= 0;
            valid_mask_q <= 8'b0;
            filled_q <= 2'b0;
            candidate_q <= 3'b0;
            candidate_valid_q <= 0;
            candidate_changed_q <= 0;
            consecutive_q <= 16'b0;
            hall_state_o <= 3'b0;
            hall_sample_valid_o <= 1'b0;
            hall_update_evt_o <= 1'b0;
            hall_seq_o <= 16'b0;
        end else begin
            hall_update_evt_o <= hall_change_now_o;
            if (reconfigure) begin
                configured_q <= 1'b1;
                filter_ticks_q <= filter_ticks_next_i;
                // Precompute max(N-2,0). For N=0/1 accept the first
                // sample. For N=2 a single preceding sample suffices.
                threshold_q <= filter_ticks_next_i < 16'd2 ? 16'd0 : filter_ticks_next_i - 16'd2;
                bypass_q <= filter_ticks_next_i <= 16'd1;
                enough_q <= 0;
                valid_q <= 0;
                valid_mask_q <= valid_mask_next_i;
                // Discard in-flight samples. The sequence remains monotonic
                // modulo 2^16 even if the same code is confirmed again.
                filled_q <= 2'b0;
                candidate_q <= 3'b0;
                candidate_valid_q <= 0;
                candidate_changed_q <= 0;
                consecutive_q <= 16'b0;
                hall_sample_valid_o <= 1'b0;
            end else if (configured_q) begin
                filled_q <= {filled_q[0], 1'b1};
                if (filled_q[1]) begin
                    candidate_q <= hall_sync_q;
                    candidate_valid_q <= candidate_valid_o;
                    // At publication different_now still uses the old
                    // state. Consume this change to prevent a duplicate.
                    candidate_changed_q <= different_now && !hall_change_now_o;
                    // After a mismatch the new streak has length one.
                    // On a match its length increases by one (or saturates).
                    enough_q <= candidate_matches ? (consecutive_q >= threshold_q) :
                                                   (threshold_q == 0);
                    if (!candidate_matches)
                        consecutive_q <= 16'd1;
                    else if (consecutive_q < filter_ticks_q)
                        consecutive_q <= consecutive_q + 1'b1;
                    if (hall_change_now_o) begin
                        valid_q <= valid_after_edge_o;
                        hall_state_o <= hall_sync_q;
                        hall_sample_valid_o <= 1'b1;
                        hall_seq_o <= hall_seq_o + 1'b1;
                    end
                end
            end
        end
    end
endmodule
`default_nettype wire
