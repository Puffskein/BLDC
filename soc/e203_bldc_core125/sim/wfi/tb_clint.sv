`timescale 1ns/1ps
module tb_clint;
reg clk=0,rst_n=0,rtc=0,stop=0;
always #5 clk=~clk;
always #43 rtc=~rtc;
reg valid=0,rd=0;
reg [31:0] addr=0,data=0;
wire ready,rvalid,err,irq,softirq;
wire [31:0] rdata;
e203_subsys_clint dut(
 .clk(clk),.rst_n(rst_n),.tm_stop(stop),.aon_rtcToggle_a(rtc),
 .clint_icb_cmd_valid(valid),.clint_icb_cmd_ready(ready),
 .clint_icb_cmd_addr(addr),.clint_icb_cmd_read(rd),
 .clint_icb_cmd_wdata(data),.clint_icb_cmd_wmask(4'hf),
 .clint_icb_rsp_valid(rvalid),.clint_icb_rsp_ready(1'b1),
 .clint_icb_rsp_rdata(rdata),.clint_icb_rsp_err(err),
 .clint_tmr_irq(irq),.clint_sft_irq(softirq));
task bus(input bit read_op,input [31:0] offset,input [31:0] value,output [31:0] result);
begin
 @(negedge clk);valid=1;rd=read_op;addr=32'h02000000+offset;data=value;
 @(posedge clk);while(!ready) @(posedge clk);
 @(negedge clk);valid=0;
 // CLINT response is registered, read it before the accepting edge.
 while(!rvalid) @(negedge clk);
 if(err) $fatal(1,"CLINT bus error");
 result=rdata;
 @(posedge clk); @(negedge clk);
end
endtask
reg [31:0] a,b,dummy;
initial begin
 repeat(4) @(negedge clk);rst_n=1;
 bus(0,'h4004,32'hffffffff,dummy);bus(0,'h4000,32'hffffffff,dummy);
 bus(1,'hbff8,0,a);repeat(30) @(negedge clk);bus(1,'hbff8,0,b);
 if(b<=a) $fatal(1,"MTIME did not advance across RTC synchronizer");
 bus(0,'h4004,32'hffffffff,dummy);bus(0,'h4000,b+20,dummy);bus(0,'h4004,0,dummy);
 if(irq) $fatal(1,"timer fired early");
 wait(irq); // Global watchdog bounds this wait.
 bus(0,'h4004,32'hffffffff,dummy);bus(0,'h4000,32'hffffffff,dummy);
 repeat(4) @(negedge clk);if(irq) $fatal(1,"timer IRQ not cleared by future compare");
 $display("PASS: CLINT RTC synchronization, MTIME advance, compare interrupt and disarm");$finish;
end
initial begin #20000;$fatal(1,"CLINT watchdog");end
endmodule
