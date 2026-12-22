`timescale 1ns/1ps
// BLDC CDC transport only. No register file, PWM, Hall filter or protection IP.
module bldc_cdc #(
    parameter integer DT_W = 12,
    parameter integer CFG_W = 91 + DT_W,
    parameter integer SNAP_W = 82,
    parameter integer CMD_ARG_W = 32
) (
    input wire clk_bus_i, rst_bus_ni, clk_motor_i, rst_motor_ni,
    input wire safe_async_ni,
    output wire rst_bus_link_no, rst_motor_link_no,
    output wire s_link_up_o, m_link_up_o,
    input wire s_cfg_valid_i, output wire s_cfg_ready_o,
    input wire [CFG_W-1:0] s_cfg_data_i,
    output wire s_cfg_done_o, output wire [3:0] s_cfg_result_o,
    output wire m_cfg_valid_o, input wire m_cfg_ready_i,
    output wire [CFG_W-1:0] m_cfg_data_o,
    input wire m_cfg_done_i, input wire [3:0] m_cfg_result_i,
    input wire s_cmd_valid_i, output wire s_cmd_ready_o,
    input wire [2:0] s_cmd_opcode_i, input wire [CMD_ARG_W-1:0] s_cmd_arg_i,
    output wire s_cmd_done_o, output wire [3:0] s_cmd_result_o,
    output wire m_cmd_valid_o, input wire m_cmd_ready_i,
    output wire [2:0] m_cmd_opcode_o, output wire [CMD_ARG_W-1:0] m_cmd_arg_o,
    input wire m_cmd_done_i, input wire [3:0] m_cmd_result_i,
    input wire s_stop_req_i, output wire s_stop_ack_o,
    output wire m_stop_req_o, input wire m_stop_ack_i,
    input wire s_snap_valid_i, output wire s_snap_ready_o,
    output wire s_snap_done_o, output wire [SNAP_W-1:0] s_snap_data_o,
    output wire m_snap_valid_o, input wire m_snap_ready_i,
    input wire m_snap_done_i, input wire [SNAP_W-1:0] m_snap_data_i
);
    // Peripheral-wide reset escalation: owners MUST use these resets too.
    wire reset_all_n = rst_bus_ni & rst_motor_ni & safe_async_ni;
    wire motor_up_bus, bus_up_motor;
    wire cfg_ready, cmd_ready, unused_snap_data;
    localparam integer CMD_W = 3 + CMD_ARG_W;
    wire [CMD_W-1:0] cmd_bundle;
    bldc_cdc_reset_sync u_bus_reset(clk_bus_i, reset_all_n, rst_bus_link_no);
    bldc_cdc_reset_sync u_motor_reset(clk_motor_i, reset_all_n, rst_motor_link_no);
    bldc_cdc_sync u_motor_up(clk_bus_i, rst_bus_link_no, rst_motor_link_no, motor_up_bus);
    bldc_cdc_sync u_bus_up(clk_motor_i, rst_motor_link_no, rst_bus_link_no, bus_up_motor);
    assign s_link_up_o = rst_bus_link_no && motor_up_bus;
    assign m_link_up_o = rst_motor_link_no && bus_up_motor;

    // Reject NEW entries during STOP; never block already accepted requests.
    // Motor core must consume/abort old requests while stop is asserted.
    assign s_cfg_ready_o = cfg_ready && !s_stop_req_i;
    assign s_cmd_ready_o = cmd_ready && !s_stop_req_i;
    bldc_cdc_mailbox #(.DATA_W(CFG_W), .RESULT_W(4), .REGISTER_RX(1)) u_cfg (
        .s_clk_i(clk_bus_i), .s_rst_ni(rst_bus_link_no), .s_link_up_i(s_link_up_o),
        .s_valid_i(s_cfg_valid_i && !s_stop_req_i), .s_ready_o(cfg_ready),
        .s_data_i(s_cfg_data_i), .s_done_o(s_cfg_done_o), .s_result_o(s_cfg_result_o),
        .m_clk_i(clk_motor_i), .m_rst_ni(rst_motor_link_no), .m_link_up_i(m_link_up_o),
        .m_valid_o(m_cfg_valid_o), .m_ready_i(m_cfg_ready_i), .m_data_o(m_cfg_data_o),
        .m_done_i(m_cfg_done_i), .m_result_i(m_cfg_result_i)
    );
    bldc_cdc_mailbox #(.DATA_W(CMD_W), .RESULT_W(4), .REGISTER_RX(1)) u_cmd (
        .s_clk_i(clk_bus_i), .s_rst_ni(rst_bus_link_no), .s_link_up_i(s_link_up_o),
        .s_valid_i(s_cmd_valid_i && !s_stop_req_i), .s_ready_o(cmd_ready),
        .s_data_i({s_cmd_opcode_i, s_cmd_arg_i}), .s_done_o(s_cmd_done_o), .s_result_o(s_cmd_result_o),
        .m_clk_i(clk_motor_i), .m_rst_ni(rst_motor_link_no), .m_link_up_i(m_link_up_o),
        .m_valid_o(m_cmd_valid_o), .m_ready_i(m_cmd_ready_i), .m_data_o(cmd_bundle),
        .m_done_i(m_cmd_done_i), .m_result_i(m_cmd_result_i)
    );
    assign {m_cmd_opcode_o, m_cmd_arg_o} = cmd_bundle;
    bldc_cdc_mailbox #(.DATA_W(1), .RESULT_W(SNAP_W)) u_snap (
        .s_clk_i(clk_bus_i), .s_rst_ni(rst_bus_link_no), .s_link_up_i(s_link_up_o),
        .s_valid_i(s_snap_valid_i), .s_ready_o(s_snap_ready_o), .s_data_i(1'b0),
        .s_done_o(s_snap_done_o), .s_result_o(s_snap_data_o),
        .m_clk_i(clk_motor_i), .m_rst_ni(rst_motor_link_no), .m_link_up_i(m_link_up_o),
        .m_valid_o(m_snap_valid_o), .m_ready_i(m_snap_ready_i), .m_data_o(unused_snap_data),
        .m_done_i(m_snap_done_i), .m_result_i(m_snap_data_i)
    );
    // Both inputs must be registered levels from owners using link resets.
    // Avoid combinational qualification before the first synchronizer stage.
    bldc_cdc_sync u_stop_req(clk_motor_i, rst_motor_link_no,
                            s_stop_req_i, m_stop_req_o);
    bldc_cdc_sync u_stop_ack(clk_bus_i, rst_bus_link_no,
                            m_stop_ack_i, s_stop_ack_o);
endmodule
