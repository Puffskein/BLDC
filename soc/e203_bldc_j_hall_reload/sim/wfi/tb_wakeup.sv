`timescale 1ns/1ps
`include "e203_defines.v"
module tb_wakeup;
reg clk=0, rst_n=0, issue_wfi=0, ext=0, tmr=0, meie=1, mtie=1;
always #5 clk=~clk;
wire sleeping;
e203_exu_excp dut(
.wfi_halt_ifu_ack(1'b1),
.wfi_halt_exu_ack(1'b1),
.amo_wait('0),
.alu_excp_i_valid('0),
.alu_excp_i_ld('0),
.alu_excp_i_stamo('0),
.alu_excp_i_misalgn('0),
.alu_excp_i_buserr('0),
.alu_excp_i_ecall('0),
.alu_excp_i_ebreak('0),
.alu_excp_i_wfi(issue_wfi),
.alu_excp_i_ifu_misalgn('0),
.alu_excp_i_ifu_buserr('0),
.alu_excp_i_ifu_ilegl('0),
.alu_excp_i_badaddr(32'b0),
.alu_excp_i_pc(32'b0),
.alu_excp_i_instr(32'b0),
.alu_excp_i_pc_vld(1'b1),
.longp_excp_i_valid('0),
.longp_excp_i_ld('0),
.longp_excp_i_st('0),
.longp_excp_i_buserr('0),
.longp_excp_i_insterr('0),
.longp_excp_i_badaddr(32'b0),
.longp_excp_i_pc(32'b0),
.excpirq_flush_ack(1'b1),
.csr_mtvec_r(32'b0),
.cmt_dret_ena('0),
.cmt_ena(issue_wfi),
.dbg_irq_r('0),
.lcl_irq_r('0),
.ext_irq_r(ext),
.sft_irq_r('0),
.tmr_irq_r(tmr),
.status_mie_r(1'b0),
.mtie_r(mtie),
.msie_r('0),
.meie_r(meie),
.dbg_mode('0),
.dbg_halt_r('0),
.dbg_step_r('0),
.dbg_ebreakm_r('0),
.oitf_empty(1'b1),
.u_mode('0),
.s_mode('0),
.h_mode('0),
.m_mode(1'b1),
.clk(clk),
.rst_n(rst_n), .core_wfi(sleeping));
task enter_sleep;
begin
 @(negedge clk); issue_wfi=1;
 @(negedge clk); issue_wfi=0;
 repeat(4) @(negedge clk);
 if(sleeping !== 1) $fatal(1,"WFI did not enter wait");
end
endtask
initial begin
 repeat(4) @(negedge clk); rst_n=1;
 enter_sleep(); ext=1;
 repeat(3) @(negedge clk);
 if(sleeping !== 0) $fatal(1,"external IRQ did not wake with MIE=0");
 ext=0; enter_sleep(); tmr=1;
 repeat(3) @(negedge clk);
 if(sleeping !== 0) $fatal(1,"timer IRQ did not wake with MIE=0");
 tmr=0; meie=0; enter_sleep(); ext=1;
 repeat(3) @(negedge clk);
 if(sleeping !== 1) $fatal(1,"disabled individual interrupt woke CPU");
 meie=1; repeat(3) @(negedge clk);
 if(sleeping !== 0) $fatal(1,"pending IRQ failed to wake on enable");
 ext=0; tmr=1; issue_wfi=1;
 repeat(3) @(negedge clk); issue_wfi=0;
 if(sleeping !== 0) $fatal(1,"pending-before-WFI race lost wake");
 $display("PASS: E203 exception RTL wakes for MEIE/MTIE with global MIE=0"); $finish;
end
initial begin #10000; $fatal(1,"wakeup watchdog"); end
endmodule
