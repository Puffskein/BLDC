`timescale 1ns/1ps
// Single outstanding, four-phase request/completion mailbox; no FIFO.
// OWNERSHIP CONTRACT:
// - Source owns/freeze s_data_i before accepting valid/ready and holds it
//   until s_done_o (which includes return-to-zero cleanup).
// - Destination owns/freeze m_result_i at m_done_i and holds it until the
//   next m_valid_o/m_ready_i acceptance. done itself is a LOCAL pulse.
// - No full payload copy is made here. Bundled-data paths require explicit
//   physical delay bounds; two-flop CONTROL synchronization is not enough.
// - Either endpoint reset MUST reset both endpoints and their owners.
module bldc_cdc_mailbox #(
    parameter integer DATA_W = 1,
    parameter integer RESULT_W = 4
) (
    input wire s_clk_i, s_rst_ni, s_link_up_i,
    input wire s_valid_i, output wire s_ready_o,
    input wire [DATA_W-1:0] s_data_i,
    output reg s_done_o, output reg [RESULT_W-1:0] s_result_o,
    input wire m_clk_i, m_rst_ni, m_link_up_i,
    output wire m_valid_o, input wire m_ready_i,
    output wire [DATA_W-1:0] m_data_o,
    input wire m_done_i, input wire [RESULT_W-1:0] m_result_i
);
    localparam IDLE = 2'd0, WAIT_ACK = 2'd1, DRAIN = 2'd2;
    reg [1:0] state_q;
    reg req_q, ack_q, active_q;
    wire req_sync, ack_sync;
    bldc_cdc_sync u_req_sync(m_clk_i, m_rst_ni, req_q, req_sync);
    bldc_cdc_sync u_ack_sync(s_clk_i, s_rst_ni, ack_q, ack_sync);
    assign s_ready_o = s_link_up_i && (state_q == IDLE) && !s_done_o;
    assign m_valid_o = m_link_up_i && req_sync && !active_q && !ack_q;
    assign m_data_o = s_data_i;

    always @(posedge s_clk_i or negedge s_rst_ni) begin
        if (!s_rst_ni) begin
            state_q <= IDLE; req_q <= 1'b0; s_done_o <= 1'b0;
            s_result_o <= {RESULT_W{1'b0}};
        end else begin
            s_done_o <= 1'b0;
            case (state_q)
                IDLE: if (s_valid_i && s_ready_o) begin
                    req_q <= 1'b1; state_q <= WAIT_ACK;
                end
                WAIT_ACK: if (ack_sync) begin
                    s_result_o <= m_result_i;
                    req_q <= 1'b0; state_q <= DRAIN;
                end
                DRAIN: if (!ack_sync) begin
                    s_done_o <= 1'b1; state_q <= IDLE;
                end
                default: begin state_q <= IDLE; req_q <= 1'b0; end
            endcase
        end
    end

    always @(posedge m_clk_i or negedge m_rst_ni) begin
        if (!m_rst_ni) begin active_q <= 1'b0; ack_q <= 1'b0; end
        else begin
            if (m_valid_o && m_ready_i) active_q <= 1'b1;
            // Allow a destination to complete on its acceptance edge.
            if ((active_q || (m_valid_o && m_ready_i)) && m_done_i) begin
                active_q <= 1'b0; ack_q <= 1'b1;
            end
            if (ack_q && !req_sync) ack_q <= 1'b0;
        end
    end
endmodule
