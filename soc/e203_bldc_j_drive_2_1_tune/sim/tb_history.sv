`timescale 1ns/1ps
`default_nettype none
// Deliberately accelerated frames: exercise ordering and watchdog in isolation.
module tb_history;
    reg clk=0, rst_n=0, arm=0, stop=0, trip=0, crossed=0, sel=0;
    reg [5:0] idx=0;
    reg [127:0] packet=0;
    reg [35:0] zero={12'd2055,12'd2054,12'd2054};
    wire [31:0] a,b,z0,z1;
    wire [127:0] row;
    wire [15:0] seq=packet[99:84];
    wire [15:0] read_seq=row[99:84];
    wire [5:0] a_count=a[29:24], b_count=b[29:24];
    wire [4:0] a_mark=a[18:14], b_mark=b[18:14];
    wire a_hit=a[30], b_hit=b[30], busy=a[31], late=b[13];
    always #25 clk=~clk;
    bldc_history h(.clk_i(clk),.rst_ni(rst_n),.arm_i(arm),.end_i(stop),
        .first_trip_i(trip),.crossed_i(crossed),.zero_i(zero),.packet_i(packet),
        .select_i(sel),.index_i(idx),.header_a_o(a),.header_b_o(b),
        .z0_o(z0),.z1_o(z1),.row_o(row));
    task automatic check(input logic ok,input string msg);
        if (ok !== 1'b1) $fatal(1,"%s at %t",msg,$time);
    endtask
    task automatic start;
        arm=1; @(negedge clk); arm=0;
        check(busy && a_count==0 && b_count==0,"new arm");
    endtask
    task automatic put(input integer n,input bit c,input bit t,input bit e,input bit f);
        packet=0; packet[120]=f; packet[99:84]=n[15:0];
        crossed=c; trip=t; stop=e;
        @(negedge clk); packet=0; crossed=0; trip=0; stop=0; @(negedge clk);
    endtask
    task automatic read(input integer address,input integer n,input bit frame);
        idx=address[5:0]; sel=1; @(negedge clk); sel=0; @(negedge clk);
        check(read_seq==n[15:0] && row[120]==frame,"ring read");
    endtask
    integer i;
    initial begin
        $dumpfile("history.vcd");
        $dumpvars(1,tb_history);
        repeat(2) @(negedge clk); rst_n=1; start();
        for(i=0;i<101;i=i+1) put(i+65500,i==41 || i==43,i==90,i==91,1);
        check(!busy && a_hit && b_hit && a_count==32 && b_count==32,"two full windows");
        check(a_mark==9 && b_mark==26 && a[23:19]==18 && b[23:19]==3,"pointers");
        for(i=18;i<=49;i=i+1) read(i%32,i+65500,1);
        for(i=67;i<=98;i=i+1) read(32+i%32,i+65500,1);
        check(z0=={8'd0,12'd2054,12'd2054} && z1==2055,"zero bank");
        $display("PASS ring chronological order, independent triggers, 16-bit SEQ wrap, no retrigger");
        start(); put(701,1,1,0,1);
        for(i=702;i<=709;i=i+1) put(i,0,0,0,1);
        check(!busy && a_count==9 && b_count==9 && a_hit && b_hit,"short capture");
        read(0,701,1); read(32,701,1); read(31,0,0); read(63,0,0);
        $display("PASS one-frame simultaneous trigger, eight post frames, old rows hidden");
        start(); put(850,0,0,0,1); put(850,0,0,1,0);
        for(i=851;i<=858;i=i+1) put(i,0,0,0,1);
        check(!busy && !a_hit && b_hit && a_count==1 && b_count==10 && !late,"normal stop");
        read(33,850,0); read(34,851,1);
        $display("PASS no invented sample on disarm, prior trigger state cleared");
        start(); put(1,0,0,0,1); put(1,0,1,0,0);
        check(busy && !late,"early timeout"); repeat(8200) @(negedge clk);
        check(!busy && late && b_hit && !a_hit && b_count==2,"missing tail");
        read(33,1,0);
        $display("PASS frameless trip, bounded post-trigger timeout at 409.6 us");
        $finish;
    end
endmodule
`default_nettype wire
