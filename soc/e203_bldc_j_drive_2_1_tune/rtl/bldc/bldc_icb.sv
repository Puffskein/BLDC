`timescale 1ns/1ps
`default_nettype none
// E203 O13 slave. Cross the IRQ as one registered level and the snapshots
// through the existing bundled-data protocol. No multi-bit bitwise sampling.
module bldc_icb #(
    parameter integer TIMEOUT_TICKS=100000000,
    parameter integer PHASE_TIMEOUT_TICKS=10000,
    parameter integer MIN_DEAD_TICKS=1,
    parameter integer SYNC_LINK_SAFETY=0
) (
    input wire clk_bus_i, rst_bus_ni, clk_motor_i, rst_motor_ni, safe_async_ni,
    input wire icb_cmd_valid_i, output wire icb_cmd_ready_o,
    input wire [31:0] icb_cmd_addr_i, input wire icb_cmd_read_i,
    input wire [31:0] icb_cmd_wdata_i, input wire [3:0] icb_cmd_wmask_i,
    output wire icb_rsp_valid_o, input wire icb_rsp_ready_i,
    output wire [31:0] icb_rsp_rdata_o, output wire icb_rsp_err_o,
    input  wire [2:0] adc_din_i,
    output wire       adc_nsel_o, adc_sck_o,
    input wire [2:0] hall_async_i, input wire break_async_i,
    output wire [2:0] hi_on_o, lo_on_o, output wire irq_o,
    output wire drive_permit_o
);
    wire rst_b_n, rst_m_n, link_up, irq_motor;
    wire s_cfg_valid, m_cfg_valid;
    wire s_cfg_ready, m_cfg_ready;
    wire [102:0] s_cfg_data, m_cfg_data;
    wire s_cfg_done, m_cfg_done;
    wire [3:0] s_cfg_result, m_cfg_result;
    wire s_cmd_valid, m_cmd_valid;
    wire s_cmd_ready, m_cmd_ready;
    wire [2:0] s_cmd_opcode, m_cmd_opcode;
    wire [24:0] s_cmd_arg, m_cmd_arg;
    wire s_cmd_done, m_cmd_done;
    wire [3:0] s_cmd_result, m_cmd_result;
    wire s_stop_req, m_stop_req;
    wire s_stop_ack, m_stop_ack;
    wire s_snap_valid, m_snap_valid;
    wire s_snap_ready, m_snap_ready;
    wire s_snap_done, m_snap_done;
    wire [81:0] s_snap_data, m_snap_data;
    wire adc_trip, adc_motor_trip, adc_frame, adc_run, adc_period;
    wire adc_launch, adc_fault, adc_synced;
    wire drive_mode, drive_sync, drive_permit;
    wire [20:0] capture_hall;
    wire [6:0] capture_drive;
    wire [47:0] capture_data;
    // STOP cuts permission on acceptance, while the normal STOP handshake
    // drains old commands. Release cannot precede the motor-side clear.
    assign drive_permit_o = drive_permit && !s_stop_req && rst_b_n;
    // Synchronize the *registered* session state only, never the fast
    // asynchronous mask. Used only by GUARD_STAT and ADC_STAT readback.
    bldc_cdc_sync u_drive_sync (
        .clk_i(clk_bus_i), .rst_ni(rst_b_n), .async_i(drive_mode), .sync_o(drive_sync));
    bldc_adc_sync u_adc_sync (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_m_n),
        .run_i(adc_run), .period_i(adc_period),
        .clk_bus_i(clk_bus_i), .rst_bus_ni(rst_b_n),
        .frame_i(adc_frame), .trigger_o(adc_launch), .fault_o(adc_fault),
        .synced_o(adc_synced), .motor_trip_o(adc_motor_trip)
    );
    // This is an observer only. The logic-side commands are separate
    // from the pad permission and cannot measure external gate voltages.
    bldc_capture u_capture (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_m_n),
        .run_i(adc_run), .period_i(adc_period), .hall_i(capture_hall),
        .hi_i(capture_drive[2:0]), .lo_i(capture_drive[5:3]),
        .permit_i(capture_drive[6] && !s_stop_req && rst_b_n),
        .clk_bus_i(clk_bus_i), .rst_bus_ni(rst_b_n),
        .cs_i(adc_nsel_o), .sck_i(adc_sck_o), .frame_i(adc_frame),
        .fault_i(adc_fault), .capture_o(capture_data)
    );
    bldc_regs u_regs (
        .capture_i(capture_data),
        .adc_launch_i(adc_launch), .adc_fault_i(adc_fault),
        .adc_synced_i(adc_synced), .adc_frame_o(adc_frame), .drive_sync_i(drive_sync),
        .adc_din_i(adc_din_i), .adc_nsel_o(adc_nsel_o), .adc_sck_o(adc_sck_o),
        .adc_trip_o(adc_trip),
        .clk_bus_i(clk_bus_i), .rst_bus_ni(rst_bus_ni),
        .rst_bus_link_ni(rst_b_n), .link_up_i(link_up), .irq_i(irq_o),
        .icb_cmd_valid_i(icb_cmd_valid_i), .icb_cmd_ready_o(icb_cmd_ready_o),
        .icb_cmd_addr_i(icb_cmd_addr_i), .icb_cmd_read_i(icb_cmd_read_i),
        .icb_cmd_wdata_i(icb_cmd_wdata_i), .icb_cmd_wmask_i(icb_cmd_wmask_i),
        .icb_rsp_valid_o(icb_rsp_valid_o), .icb_rsp_ready_i(icb_rsp_ready_i),
        .icb_rsp_rdata_o(icb_rsp_rdata_o), .icb_rsp_err_o(icb_rsp_err_o),
        .cfg_valid_o(s_cfg_valid),
        .cfg_ready_i(s_cfg_ready),
        .cfg_data_o(s_cfg_data),
        .cfg_done_i(s_cfg_done),
        .cfg_result_i(s_cfg_result),
        .cmd_valid_o(s_cmd_valid),
        .cmd_ready_i(s_cmd_ready),
        .cmd_opcode_o(s_cmd_opcode),
        .cmd_arg_o(s_cmd_arg),
        .cmd_done_i(s_cmd_done),
        .cmd_result_i(s_cmd_result),
        .stop_req_o(s_stop_req),
        .stop_ack_i(s_stop_ack),
        .snap_valid_o(s_snap_valid),
        .snap_ready_i(s_snap_ready),
        .snap_done_i(s_snap_done),
        .snap_data_i(s_snap_data));
    // On board19 the system reset counter releases at sys20's falling
    // edge. Qualify the link's safety release in parallel with the ICB
    // reset synchronizer. Only sys20 rising-edge flops then release the
    // motor reset chain. Assertion is asynchronous even with both clocks
    // stopped. Raw safety still reaches u_core directly. Keep the ICB
    // response owner independent of a safety-only reset.
    wire link_safe_n;
    generate if (SYNC_LINK_SAFETY != 0) begin : g_link_safety
        bldc_cdc_reset_sync u_safety_release (
            .clk_i(clk_bus_i), .async_rst_ni(safe_async_ni), .rst_no(link_safe_n)
        );
    end else begin : g_direct_safety
        assign link_safe_n = safe_async_ni;
    end endgenerate
    bldc_cdc #(.CFG_W(103), .SNAP_W(82), .CMD_ARG_W(25)) u_cdc (
        .clk_bus_i(clk_bus_i), .rst_bus_ni(rst_bus_ni),
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni),
        .safe_async_ni(link_safe_n), .rst_bus_link_no(rst_b_n),
        .rst_motor_link_no(rst_m_n), .s_link_up_o(link_up), .m_link_up_o(),
        .s_cfg_valid_i(s_cfg_valid),
        .s_cfg_ready_o(s_cfg_ready),
        .s_cfg_data_i(s_cfg_data),
        .s_cfg_done_o(s_cfg_done),
        .s_cfg_result_o(s_cfg_result),
        .s_cmd_valid_i(s_cmd_valid),
        .s_cmd_ready_o(s_cmd_ready),
        .s_cmd_opcode_i(s_cmd_opcode),
        .s_cmd_arg_i(s_cmd_arg),
        .s_cmd_done_o(s_cmd_done),
        .s_cmd_result_o(s_cmd_result),
        .s_stop_req_i(s_stop_req),
        .s_stop_ack_o(s_stop_ack),
        .s_snap_valid_i(s_snap_valid),
        .s_snap_ready_o(s_snap_ready),
        .s_snap_done_o(s_snap_done),
        .s_snap_data_o(s_snap_data),
        .m_cfg_valid_o(m_cfg_valid),
        .m_cfg_ready_i(m_cfg_ready),
        .m_cfg_data_o(m_cfg_data),
        .m_cfg_done_i(m_cfg_done),
        .m_cfg_result_i(m_cfg_result),
        .m_cmd_valid_o(m_cmd_valid),
        .m_cmd_ready_i(m_cmd_ready),
        .m_cmd_opcode_o(m_cmd_opcode),
        .m_cmd_arg_o(m_cmd_arg),
        .m_cmd_done_i(m_cmd_done),
        .m_cmd_result_i(m_cmd_result),
        .m_stop_req_o(m_stop_req),
        .m_stop_ack_i(m_stop_ack),
        .m_snap_valid_o(m_snap_valid),
        .m_snap_ready_i(m_snap_ready),
        .m_snap_done_i(m_snap_done),
        .m_snap_data_i(m_snap_data));
    // The motor port is logical active-high. The separate board wrapper
    // owns polarity and the independent physical output interlock.
    // rst_m_n includes bus, motor and safety resets, released on clk_motor_i.
    // Share it with the core. Raw safety remains an output interlock.
    bldc_core #(.DT_W(12), .MIN_DEAD_TICKS(MIN_DEAD_TICKS), .LINK_RESET_SYNCED(1),
        .CMD_PRECHECKED(1), .BLANK_FIRST(1),
        .PHASE_TIMEOUT_TICKS(PHASE_TIMEOUT_TICKS), .TIMEOUT_TICKS(TIMEOUT_TICKS)) u_core (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_m_n), .safe_async_ni(safe_async_ni),
        .break_async_i(break_async_i | adc_trip | adc_motor_trip),
        .drive_mode_o(drive_mode), .drive_permit_o(drive_permit), .capture_hall_o(capture_hall),
        .capture_drive_o(capture_drive),
        .adc_run_o(adc_run), .adc_period_o(adc_period), .hall_async_i(hall_async_i),
        .irq_motor_o(irq_motor), .hi_on_o(hi_on_o), .lo_on_o(lo_on_o),
        .cfg_valid_i(m_cfg_valid),
        .cfg_ready_o(m_cfg_ready),
        .cfg_data_i(m_cfg_data),
        .cfg_done_o(m_cfg_done),
        .cfg_result_o(m_cfg_result),
        .cmd_valid_i(m_cmd_valid),
        .cmd_ready_o(m_cmd_ready),
        .cmd_opcode_i(m_cmd_opcode),
        .cmd_arg_i({7'b0, m_cmd_arg}),
        .cmd_done_o(m_cmd_done),
        .cmd_result_o(m_cmd_result),
        .stop_req_i(m_stop_req),
        .stop_ack_o(m_stop_ack),
        .snap_valid_i(m_snap_valid),
        .snap_ready_o(m_snap_ready),
        .snap_done_o(m_snap_done),
        .snap_data_o(m_snap_data));
    bldc_cdc_sync u_irq_cdc (
        .clk_i(clk_bus_i),.rst_ni(rst_b_n),.async_i(irq_motor),.sync_o(irq_o));
endmodule
`default_nettype wire
