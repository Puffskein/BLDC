`timescale 1ns/1ps
// Single outstanding, four-phase request/completion mailbox; no FIFO.
// OWNERSHIP CONTRACT:
// - Source owns/freeze s_data_i before accepting valid/ready and holds it
//   until s_done_o (which includes return-to-zero cleanup).
// - Destination owns/freeze m_result_i at m_done_i and holds it until the
//   next m_valid_o/m_ready_i acceptance. done itself is a LOCAL pulse.
// - REGISTER_RX captures a frozen payload after the synchronized request.
//   All bundled-data paths (including the return path) require explicit
//   physical delay bounds; two-flop CONTROL synchronization is not enough.
// - Either endpoint reset MUST reset both endpoints and their owners.
module bldc_cdc_mailbox #(
    parameter integer DATA_W = 1,
    parameter integer RESULT_W = 4,
    parameter integer REGISTER_RX = 0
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
    wire offered = m_link_up_i && req_sync && !active_q && !ack_q;
    generate if (REGISTER_RX != 0) begin : g_rx
        // Sample only once per synchronized request. Keep the word through
        // downstream processing (including a possible PWM frame wait).
        (* syn_preserve = 1 *) reg [DATA_W-1:0] data_q;
        reg valid_q;
        // Reset only the ownership bit. Until valid_q, payload bits are
        // don't-care (including stale data after reset). This avoids
        // extra asynchronous reset loads across the two receiver banks.
        always @(posedge m_clk_i)
            if (offered && !valid_q) data_q <= s_data_i;
        always @(posedge m_clk_i or negedge m_rst_ni) begin
            if (!m_rst_ni) begin
                valid_q <= 1'b0;
            end else if (valid_q) begin
                // STOP must let the core consume and abort the old request.
                if (m_valid_o && m_ready_i) valid_q <= 1'b0;
            end else if (offered) begin
                valid_q <= 1'b1;
            end
        end
        assign m_data_o = data_q;
        assign m_valid_o = valid_q && m_link_up_i;
    end else begin : g_direct
        assign m_valid_o = offered;
        assign m_data_o = s_data_i;
    end endgenerate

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
