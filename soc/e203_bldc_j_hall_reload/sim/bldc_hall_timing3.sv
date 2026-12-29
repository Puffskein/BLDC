`timescale 1ns/1ps
`default_nettype none
// Motor domain. The mask defines legal *codes*. Order, direction and the
// electrical mapping of a particular motor belong to the firmware.
module bldc_hall_timing3 #(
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
    output wire        candidate_valid_o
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
    assign cfg_changed_o = !configured_q ||
        filter_ticks_next_i != filter_ticks_q || valid_mask_next_i != valid_mask_q;
    wire reconfigure = cfg_apply_i && (CFG_PRECHECKED != 0 || cfg_changed_o);
    // Used only together with hall_change_now_o at the confirming edge.
    assign candidate_valid_o = valid_mask_q[hall_sync_q];
    wire candidate_matches = hall_sync_q == candidate_q;
    // N >= 1 requires N consecutive samples, including this edge. Zero
    // disables additional filtering, retaining the two synchronizer stages.
    // enough_q describes the preceding run of identical samples. This
    // edge needs only the equality of the new sample, never a wide compare.
    wire stable_now = bypass_q || (candidate_matches && enough_q);
    assign hall_change_now_o = rst_motor_ni && filled_q[1] && !reconfigure &&
        stable_now && (!hall_sample_valid_o || hall_sync_q != hall_state_o);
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
                consecutive_q <= 16'b0;
                hall_sample_valid_o <= 1'b0;
            end else if (configured_q) begin
                filled_q <= {filled_q[0], 1'b1};
                if (filled_q[1]) begin
                    candidate_q <= hall_sync_q;
                    // After a mismatch the new streak has length one.
                    // On a match its length increases by one (or saturates).
                    enough_q <= candidate_matches ? (consecutive_q >= threshold_q) :
                                                   (threshold_q == 0);
                    if (!candidate_matches)
                        consecutive_q <= 16'd1;
                    else if (consecutive_q < filter_ticks_q)
                        consecutive_q <= consecutive_q + 1'b1;
                    if (hall_change_now_o) begin
                        valid_q <= candidate_valid_o;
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
