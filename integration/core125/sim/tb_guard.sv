`timescale 1ns/1ps
`default_nettype none
// Boundary cases for the timing optimizations. Reference modules are built
// from the untouched SoC sources by compare.py. This bench uses an 8 ns clock.
module tb_guard;
    reg clk=0, rst_n=1, kill=0, write_cfg=0;
    reg [1:0] req=0;
    reg [11:0] dead=0;
    reg [15:0] filter_n=0;
    reg [7:0] mask=8'h7e;
    reg [2:0] pins=1;
    reg [31:0] rnd=32'h3531ac6f;
    always #4 clk=~clk;
    wire [1:0] out,old;
    wire [25:0] h,orig;
    bldc_deadtime dt(clk,rst_n,kill,req[1],req[0],dead,out[1],out[0]);
    ref_bldc_deadtime refdt(clk,rst_n,kill,req[1],req[0],dead,old[1],old[0]);
    bldc_hall cur(.clk_motor_i(clk),.rst_motor_ni(rst_n),.hall_async_i(pins),
        .cfg_apply_i(write_cfg),.filter_ticks_next_i(filter_n),.valid_mask_next_i(mask),
        .hall_state_o(h[2:0]),.hall_sample_valid_o(h[3]),.hall_code_valid_o(h[4]),
        .hall_update_evt_o(h[5]),.hall_seq_o(h[21:6]),.hall_invalid_o(h[22]),
        .hall_change_now_o(h[23]),.cfg_changed_o(h[24]),.candidate_valid_o(h[25]));
    ref_bldc_hall refh(.clk_motor_i(clk),.rst_motor_ni(rst_n),.hall_async_i(pins),
        .cfg_apply_i(write_cfg),.filter_ticks_next_i(filter_n),.valid_mask_next_i(mask),
        .hall_state_o(orig[2:0]),.hall_sample_valid_o(orig[3]),.hall_code_valid_o(orig[4]),
        .hall_update_evt_o(orig[5]),.hall_seq_o(orig[21:6]),.hall_invalid_o(orig[22]),
        .hall_change_now_o(orig[23]),.cfg_changed_o(orig[24]),.candidate_valid_o(orig[25]));
    integer edges=0,i,j,k;
    task automatic tick;
        begin
            @(posedge clk);
            if (h!==orig) $fatal(1,"Hall decision at %0d",edges);
            #1; edges=edges+1;
            if (h!==orig || out!==old || (^out)===1'bx || out==2'b11)
                $fatal(1,"Mismatch at %0d",edges);
        end
    endtask
    initial begin
        #1; rst_n=0; repeat(3) tick(); rst_n=1;
        // Sample the delay only on entry. Cancel at any point, including
        // a pending turn-on, and retry both directions with a new delay.
        for (i=0;i<8;i=i+1) for (j=0;j<10;j=j+1)
            for(k=0;k<8;k=k+1) begin
                kill=1; tick();
                kill=0; dead=i; req=1; tick();
                dead=7-i; repeat(j) tick();
                req=k[1:0]; kill=k[2]; tick();
                req=2; kill=0; repeat(10) tick();
            end
        req=1; dead=4095; repeat(4095) tick();
        if (out!=0) $fatal(1,"early maximum delay");
        tick(); if (out!=1) $fatal(1,"maximum delay");
        for (i=0;i<=10;i=i+1) begin
            filter_n=i; mask=(i%2)?8'h55:8'h7e; write_cfg=1; tick(); write_cfg=0;
            for(j=0;j<1200;j=j+1) begin
                rnd={rnd[30:0],rnd[31]^rnd[21]^rnd[1]^rnd[0]};
                pins=rnd[2:0]; dead=rnd[14:3]; req=rnd[16:15]; kill=rnd[17];
                repeat(rnd[21:18]+1) tick();
            end
        end
        filter_n=65535; write_cfg=1; tick(); write_cfg=0;
        pins=7; repeat(65536) tick(); pins=1; repeat(65540) tick();
        if (h[2:0]!==1 || !h[4]) $fatal(1,"maximum Hall filter");
        $display("PASS guard: 8ns Hall and deadtime bounds");
        $display("LOCKSTEP edges=%0d",edges);
        $finish;
    end
    initial begin #4000000; $fatal(1,"timeout"); end
endmodule
`default_nettype wire
