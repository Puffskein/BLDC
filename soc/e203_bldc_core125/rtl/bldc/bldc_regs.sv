`timescale 1ns/1ps
`default_nettype none
// O13, 4 KiB. Bus completion is independent of asynchronous motor completion.
// Response buffering uses the CPU reset. A motor-only reset must not strand ICB.
module bldc_regs (
    input wire clk_bus_i, rst_bus_ni, rst_bus_link_ni, link_up_i, irq_i,
    input wire icb_cmd_valid_i, output wire icb_cmd_ready_o,
    input wire [31:0] icb_cmd_addr_i, icb_cmd_wdata_i,
    input wire [3:0] icb_cmd_wmask_i, input wire icb_cmd_read_i,
    output reg icb_rsp_valid_o, input wire icb_rsp_ready_i,
    output reg [31:0] icb_rsp_rdata_o, output reg icb_rsp_err_o,
    output reg cfg_valid_o, input wire cfg_ready_i, cfg_done_i,
    output reg [102:0] cfg_data_o, input wire [3:0] cfg_result_i,
    output reg cmd_valid_o, input wire cmd_ready_i, cmd_done_i,
    output reg [2:0] cmd_opcode_o, output reg [24:0] cmd_arg_o,
    input wire [3:0] cmd_result_i,
    output reg snap_valid_o, input wire snap_ready_i, snap_done_i,
    input wire [81:0] snap_data_i,
    output reg stop_req_o, input wire stop_ack_i
);
    localparam integer DT_W = 12;
    `include "bldc_defs.svh"
    localparam [11:0] ID=0, STATUS=4, FLAGS=8, RESULT=12,
        RATE=16, CCR_U=20, CCR_V=24, CCR_W=28, MODE=32, HALL_CFG=36,
        COMMIT=40, ARG=44, CMD=48, SNAP_REQ=52, STOP=56, SEQ=60, APPLIED=64,
        SNAP0=68, SNAP1=72, TICKS=76, SPEED=80;
    reg [12:0] rate_k;
    reg [31:0] argument;
    reg [16:0] u, v, w;
    reg [18:0] mode;
    reg [23:0] hall_cfg;
    reg [15:0] accept_seq, done_seq, applied_seq;
    reg [3:0] cfg_result, cmd_result;
    reg cfg_busy, cmd_busy, snap_busy, snap_ok, applied_ok, stopping;
    reg [7:0] flags;
    wire [11:0] addr = icb_cmd_addr_i[11:0];
    wire [31:0] mask = {{8{icb_cmd_wmask_i[3]}},{8{icb_cmd_wmask_i[2]}},
                        {8{icb_cmd_wmask_i[1]}},{8{icb_cmd_wmask_i[0]}}};
    wire [31:0] wd = icb_cmd_wdata_i & mask;
    reg [31:0] rd;
    reg bad;
    always @* begin
        rd = 0;
        bad = 0;
        case (addr)
            ID:       begin rd = 32'h424c4402; bad = !icb_cmd_read_i; end
            STATUS:   begin rd = {24'b0,irq_i,applied_ok,snap_ok,stopping,
                                  snap_busy,cmd_busy,cfg_busy,link_up_i}; bad = !icb_cmd_read_i; end
            FLAGS:    rd = {24'b0,flags};
            RESULT:   begin rd = {24'b0,cmd_result,cfg_result}; bad = !icb_cmd_read_i; end
            RATE:     begin rd = {19'b0,rate_k}; bad = !icb_cmd_read_i && |wd[31:13]; end
            CCR_U:    rd = {15'b0,u};
            CCR_V:    rd = {15'b0,v};
            CCR_W:    rd = {15'b0,w};
            MODE:     rd = {13'b0,mode};
            HALL_CFG: rd = {8'b0,hall_cfg};
            ARG:      rd = argument;
            // Decode all enabled bits. For example 0x08 must never alias START.
            CMD:      bad = icb_cmd_read_i || (icb_cmd_wmask_i[0] && wd >= 32'd6);
            COMMIT, SNAP_REQ, STOP: bad = icb_cmd_read_i;
            SEQ:      begin rd = {done_seq,accept_seq}; bad = !icb_cmd_read_i; end
            APPLIED:  begin rd = {16'b0,applied_seq}; bad = !icb_cmd_read_i; end
            SNAP0:    begin rd = snap_data_i[31:0]; bad = !icb_cmd_read_i; end
            SNAP1:    begin rd = {16'b0,snap_data_i[47:32]}; bad = !icb_cmd_read_i; end
            TICKS:    begin rd = snap_data_i[79:48]; bad = !icb_cmd_read_i; end
            SPEED:    begin rd = {30'b0,snap_data_i[81:80]}; bad = !icb_cmd_read_i; end
            default: bad = 1;
        endcase
        // Validate the full O13 window even when the slave is used standalone.
        if (icb_cmd_addr_i[31:12] != 20'h10040 || addr[1:0] != 0) bad = 1;
        if ((!rst_bus_link_ni || !link_up_i) && addr != STATUS && addr != ID) bad = 1;
        if (!icb_cmd_read_i) begin
            case (addr)
                CCR_U, CCR_V, CCR_W: if (|wd[31:17]) bad = 1;
                MODE: if (|(wd & ~32'h0007_0fff)) bad = 1;
                HALL_CFG: if (|wd[31:24]) bad = 1;
                COMMIT, SNAP_REQ, STOP: if (|wd[31:1]) bad = 1;
                default: ;
            endcase
        end
        // The mailbox may acquire a new result during the return-to-zero
        // handshake. Only expose it after the transaction is complete.
        if (!snap_ok && (addr==SNAP0 || addr==SNAP1 || addr==TICKS || addr==SPEED))
            rd = 0;
    end
    assign icb_cmd_ready_o = rst_bus_ni && (!icb_rsp_valid_o || icb_rsp_ready_i);
    wire take = icb_cmd_valid_i && icb_cmd_ready_o;
    wire wr = take && !icb_cmd_read_i && !bad && (|mask);
    wire [31:0] merged = (rd & ~mask) | wd;
    always @(posedge clk_bus_i or negedge rst_bus_ni) begin
        if (!rst_bus_ni) begin
            icb_rsp_valid_o <= 0; icb_rsp_err_o <= 0; icb_rsp_rdata_o <= 0;
        end else if (icb_cmd_ready_o) begin
            icb_rsp_valid_o <= take;
            if (take) begin
                icb_rsp_err_o <= bad;
                icb_rsp_rdata_o <= bad || !icb_cmd_read_i ? 0 : rd;
            end
        end
    end
    // Capture the source-owned frozen bundle on acceptance, before req rises.
    // Shadows may change immediately. Busy remains high through CDC cleanup.
    wire commit = wr && addr==COMMIT && wd[0];
    wire command = wr && addr==CMD && icb_cmd_wmask_i[0];
    wire request = wr && addr==SNAP_REQ && wd[0];
    wire stop = wr && addr==STOP && wd[0];
    wire reject_cfg = commit && (cfg_busy || !cfg_ready_i || stopping);
    wire reject_cmd = command && (cmd_busy || !cmd_ready_i || stopping);
    wire reject_snap = request && (snap_busy || !snap_ready_i);
    wire reject_stop = stop && (stopping || !link_up_i);
    // Drain old CFG/CMD while STOP stays high, then wait for both levels low.
    wire stop_done = stopping && !stop_req_o && !stop_ack_i;
    wire [7:0] set_bits = {reject_stop,reject_snap,reject_cmd,reject_cfg,
                           stop_done,snap_done_i,cmd_done_i,cfg_done_i};
    wire [7:0] clr_bits = wr && addr==FLAGS ? wd[7:0] : 8'd0;
    always @(posedge clk_bus_i or negedge rst_bus_link_ni) begin
        if (!rst_bus_link_ni) begin
            rate_k<=0; u<=0; v<=0; w<=0; mode<=0; hall_cfg<=0; argument<=0;
            cfg_data_o<=0; cmd_arg_o<=0; cmd_opcode_o<=0;
            cfg_valid_o<=0; cmd_valid_o<=0; snap_valid_o<=0; stop_req_o<=0;
            cfg_busy<=0; cmd_busy<=0; snap_busy<=0; stopping<=0;
            snap_ok<=0; applied_ok<=0; flags<=0;
            accept_seq<=0; done_seq<=0; applied_seq<=0; cfg_result<=0; cmd_result<=0;
        end else begin
            flags <= (flags & ~clr_bits) | set_bits;
            if (wr) case (addr)
                RATE:     rate_k <= merged[12:0];
                CCR_U:    u <= merged[16:0];
                CCR_V:    v <= merged[16:0];
                CCR_W:    w <= merged[16:0];
                MODE:     mode <= merged[18:0] & 19'h70fff;
                HALL_CFG: hall_cfg <= merged[23:0];
                ARG:      argument <= merged;
                default: ;
            endcase
            if (cfg_valid_o && cfg_ready_i) cfg_valid_o<=0;
            if (cmd_valid_o && cmd_ready_i) cmd_valid_o<=0;
            if (snap_valid_o && snap_ready_i) snap_valid_o<=0;
            if (commit && !reject_cfg) begin
                cfg_data_o <= {hall_cfg[23:16],mode[18],hall_cfg[15:0],
                               mode[17:16],mode[11:0],w,v,u,rate_k};
                accept_seq<=accept_seq+1'b1; cfg_busy<=1; cfg_valid_o<=1;
            end
            if (command && !reject_cmd) begin
                // Validate all 32 ARG bits before narrowing. The readable
                // shadow remains intact, even if the operation is invalid.
                cmd_opcode_o <= checked_opcode(wd[2:0], argument);
                cmd_arg_o <= argument[24:0];
                cmd_busy <= 1;
                cmd_valid_o <= 1;
            end
            if (request && !reject_snap) begin
                snap_valid_o<=1; snap_busy<=1; snap_ok<=0;
            end
            if (stop && !reject_stop) begin stopping<=1; stop_req_o<=1; end
            if (stop_req_o && stop_ack_i && !cfg_busy && !cmd_busy) stop_req_o<=0;
            if (stop_done) stopping<=0;
            if (cfg_done_i) begin
                cfg_busy<=0; cfg_result<=cfg_result_i; done_seq<=accept_seq;
                if (cfg_result_i==0) begin applied_seq<=accept_seq; applied_ok<=1; end
            end
            if (cmd_done_i) begin cmd_busy<=0; cmd_result<=cmd_result_i; end
            if (snap_done_i) begin snap_busy<=0; snap_ok<=1; end
        end
    end
endmodule
`default_nettype wire
