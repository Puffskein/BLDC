`timescale 1ns/1ps
`default_nettype none
// Each change seen at the second input flop is reported, even for one tick.
// Synchronizing individual pins does not guarantee a coherent three-bit word.
module bldc_hall (
    input  wire clk_motor_i, rst_motor_ni,
    input  wire [2:0] hall_async_i,
    input  wire cfg_apply_i,
    input  wire [7:0] valid_mask_next_i,
    output wire cfg_changed_o,
    output reg  [2:0] hall_state_o,
    output reg  hall_sample_valid_o,
    output wire hall_code_valid_o, hall_invalid_o,
    output reg  hall_update_evt_o,
    output reg  [15:0] hall_seq_o,
    // Preview of the edge about to be sampled, for command arbitration.
    output wire update_now_o,
    output reg  [2:0] state_next_o,
    output reg  [15:0] seq_next_o,
    output reg  code_valid_next_o
);
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [2:0] meta_q, sync_q;
    reg [1:0] filled_q;
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            meta_q <= 0;
            sync_q <= 0;
            filled_q <= 0;
        end else begin
            meta_q <= hall_async_i;
            sync_q <= meta_q;
            filled_q <= {filled_q[0],1'b1};
        end
    end

    reg [7:0] mask_q;
    assign cfg_changed_o = mask_q != valid_mask_next_i;
    wire restart = cfg_apply_i;
    wire sampling = filled_q[1] && (mask_q != 0);
    // Pipeline the whole decision, including the sequence. The controller
    // compares the command to this tuple in parallel with the publish edge.
    reg preview_valid_q;
    wire change = sampling && (!preview_valid_q || sync_q != state_next_o);
    assign update_now_o = preview_valid_q && (!hall_sample_valid_o || hall_state_o != state_next_o)
                          && !restart;
    assign hall_code_valid_o = hall_sample_valid_o && mask_q[hall_state_o];
    assign hall_invalid_o = hall_sample_valid_o && !mask_q[hall_state_o];

    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            mask_q <= 0;
            hall_state_o <= 0;
            hall_sample_valid_o <= 0;
            hall_update_evt_o <= 0;
            hall_seq_o <= 0;
            state_next_o <= 0;
            seq_next_o <= 0;
            preview_valid_q <= 0;
            code_valid_next_o <= 0;
        end else begin
            hall_update_evt_o <= update_now_o;
            if (restart) begin
                mask_q <= valid_mask_next_i;
                hall_sample_valid_o <= 0;
                preview_valid_q <= 0;
                code_valid_next_o <= 0;
                seq_next_o <= hall_seq_o;
            end else if (sampling) begin
                if (change) begin
                    state_next_o <= sync_q;
                    seq_next_o <= seq_next_o + 1'b1;
                    preview_valid_q <= 1;
                    code_valid_next_o <= mask_q[sync_q];
                end
                if (update_now_o) begin
                    hall_state_o <= state_next_o;
                    hall_sample_valid_o <= 1;
                    hall_seq_o <= seq_next_o;
                end
            end
        end
    end
endmodule
`default_nettype wire
