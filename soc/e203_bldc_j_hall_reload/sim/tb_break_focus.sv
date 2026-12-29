`timescale 1ns/1ps
module tb_break_focus;
reg clk=0,nrst=1,brake=0,start=0,stop=0,clear=0,cfg=0;
wire running,trip,released,brk,bad;
wire [2:0] hi,lo;
bldc_pwm_10khz dut(.clk_motor_i(clk),.rst_motor_ni(nrst),.start_i(start),.stop_i(stop),.break_async_i(brake),
 .clear_trip_i(clear),.cfg_valid_i(cfg),.rate_code_i(13'd5000),.align_i(2'b0),
 .ccr_u_i(17'd10000),.ccr_v_i(17'd5000),.ccr_w_i(17'd5000),
 .dead_ticks_i(12'd3),.sync_rect_i(1'b0),.phase_cmd_i(6'b00_11_01),
 .running_o(running),.trip_o(trip),.hi_drive_o(hi),.lo_drive_o(lo),.release_done_o(released),
 .cancel_i(3'b0),.break_sync_o(brk),.bad_drive_o(bad));
task automatic tick;
    begin #5;clk=1;#5;clk=0;end
endtask
reg blocked=0;
always @(hi or lo or blocked) if (blocked && {hi,lo}!==0) $fatal(1,"re-enable without handshake");
task automatic arm_start;
begin
    clear=1;tick();clear=0;tick();
    if (trip!==0 || dut.fast_armed_q!==1 || running!==0) $fatal(1,"clear rejected");
    cfg=1;tick();cfg=0;
    blocked=0;
    start=1;tick();start=0;repeat(6)tick();
    if({hi,lo}!==6'b001010 || bad) $fatal(1,"UV start failed");
end
endtask
initial begin
    #1;nrst=0;repeat(3)tick();nrst=1;repeat(3)tick();
    arm_start();
    brake=1;#1;blocked=1;
    if (trip!==0 || running!==1 || dut.fast_armed_q!==0 || brk!==0) $fatal(1,"async leaked onto control");
    #1;brake=0;#33;
    clear=1;tick();
    if (brk!==0 || dut.break_meta_q!==1 || running!==1) $fatal(1,"meta stage");
    tick(); if (brk!==1 || trip!==1 || running!==0) $fatal(1,"sync stage");
    repeat(6)tick();
    if (!trip || dut.fast_armed_q!==0) $fatal(1,"held clear");
    clear=0;tick();
    clear=1;start=1;tick();clear=0;start=0;tick();
    if (!trip || dut.fast_armed_q!==0 || running) $fatal(1,"clear + start accepted");
    clear=1;brake=1;tick();brake=0;clear=0;repeat(7)tick();
    if (!trip || dut.fast_armed_q!==0 || running) $fatal(1,"clear + new break");
    arm_start();
    brake=1;#2;brake=0;tick();
    brake=1;#1;brake=0;tick();
    if (!trip || dut.fast_armed_q!==0 || running) $fatal(1,"bounce");
    repeat(6)tick();
    arm_start();
    brake=1;#1;nrst=0;repeat(5)tick();
    nrst=1;repeat(5)tick();
    if (trip!==1 || brk!==1 || released!==0 || running!==0) $fatal(1,"reset overlap");
    brake=0;repeat(4)tick();
    arm_start();
    $display("PASS trip isolation, stopped clock, held CLEAR, fresh CLEAR+START, CLEAR+Break, bounce and reset overlap");
    $finish;
end
endmodule
