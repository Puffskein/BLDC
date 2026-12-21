`timescale 1ns/1ps
// Passive observer for the single-boot SoC self-test, no force or drive.
// Timestamps are in ps. Publication, request, consumption, result publication,
// bus capture and drain are separately observed, even for repeated payloads.
module mailbox_probe #(parameter integer DW=1, RW=4, ID=0)(
    input wire sclk,mclk,sv,sr,mv,mr,md,ack_sync,sd,
    input wire [DW-1:0] source, dest,
    input wire [RW-1:0] response, captured
);
    reg active=0,issued=0,taken=0,returning=0,copied=0;
    reg [DW-1:0] saved;
    reg [RW-1:0] result;
    integer count=0;
    realtime publication,request,acceptance,completion,capture;
    always @(posedge sv) begin
        if(active) $fatal(1,"duplicate publication %d",ID);
        publication=$realtime;
        #0.001;
        saved=source;
        if ((^saved)===1'bx) $fatal(1,"X in payload %d",ID);
        active=1;
    end
    always @(source) if(active && source!==saved) $fatal(1,"payload changed while pending %d",ID);
    always @(posedge sclk) begin
        if(sv && sr) begin
            if(!active || issued) $fatal(1,"request out of order %d",ID);
            issued=1;
            request=$realtime;
        end
        // The source's WAIT_ACK samples the response at this bus edge.
        if(ack_sync && active && !copied) begin
            if(!returning) $fatal(1,"premature ack %d",ID);
            capture=$realtime;
            copied=1;
            #0.001;
            if(captured!==result) $fatal(1,"incorrect return capture %d",ID);
        end
    end
    always @(posedge mclk) if(mv && mr) begin
        if(!issued || taken || dest!==saved) $fatal(1,"bad motor transfer %d",ID);
        acceptance=$realtime;
        taken=1;
    end
    always @(posedge md) begin
        if(!taken || returning) $fatal(1,"completion out of order %d",ID);
        completion=$realtime;
        #0.001;
        result=response;
        if((^result)===1'bx) $fatal(1,"X in result %d",ID);
        returning=1;
    end
    always @(response) if(returning && response!==result) $fatal(1,"unstable return %d",ID);
    always @(posedge sd) begin
        if(!copied || !active || captured!==result) $fatal(1,"bad drain %d",ID);
        count=count+1;
        $display("MAILBOX id=%0d n=%0d data_ps=%.0f req_ps=%.0f result_ps=%.0f total_ps=%.0f",
                 ID,count,(acceptance-publication)*1000,(acceptance-request)*1000,
                 (capture-completion)*1000,($realtime-publication)*1000);
        active=0;issued=0;taken=0;returning=0;copied=0;
    end
    final $display("DRAIN id=%0d n=%0d active=%0d",ID,count,active);
endmodule

`define U bench.dut.u_soc.e203_soc_ins.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_perips.u_bldc.u_cdc
module tb_mailbox;
    tb_soc_bldc bench();
    mailbox_probe #(.DW(103),.RW(4),.ID(0)) cfg (
        `U.u_cfg.s_clk_i,`U.u_cfg.m_clk_i,`U.u_cfg.s_valid_i,`U.u_cfg.s_ready_o,
        `U.u_cfg.m_valid_o,`U.u_cfg.m_ready_i,`U.u_cfg.m_done_i,`U.u_cfg.ack_sync,
        `U.u_cfg.s_done_o,`U.u_cfg.s_data_i,`U.u_cfg.m_data_o,
        `U.u_cfg.m_result_i,`U.u_cfg.s_result_o);
    mailbox_probe #(.DW(28),.RW(4),.ID(1)) cmd (
        `U.u_cmd.s_clk_i,`U.u_cmd.m_clk_i,`U.u_cmd.s_valid_i,`U.u_cmd.s_ready_o,
        `U.u_cmd.m_valid_o,`U.u_cmd.m_ready_i,`U.u_cmd.m_done_i,`U.u_cmd.ack_sync,
        `U.u_cmd.s_done_o,`U.u_cmd.s_data_i,`U.u_cmd.m_data_o,
        `U.u_cmd.m_result_i,`U.u_cmd.s_result_o);
    mailbox_probe #(.DW(1),.RW(82),.ID(2)) snap (
        `U.u_snap.s_clk_i,`U.u_snap.m_clk_i,`U.u_snap.s_valid_i,`U.u_snap.s_ready_o,
        `U.u_snap.m_valid_o,`U.u_snap.m_ready_i,`U.u_snap.m_done_i,`U.u_snap.ack_sync,
        `U.u_snap.s_done_o,`U.u_snap.s_data_i,`U.u_snap.m_data_o,
        `U.u_snap.m_result_i,`U.u_snap.s_result_o);
endmodule
`undef U
