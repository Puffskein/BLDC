// Independent arithmetic oracle for the look-ahead frame detector.
// Index is floor(t*K/5000) from elapsed motor clocks, no RTL recurrence.
`timescale 1ns/1ps
`default_nettype none
module tb_slot;
    reg clk=0, rst_n=0, clear=0, start=0, cfg=0;
    always #5 clk=~clk;
    reg [1:0] mode=0;
    reg [12:0] k=2500;
    wire [16:0] span=(mode==2)?k:2*k;
    wire [15:0] count;
    wire down,period,ready,applied,rejected,running,step;
    wire [2:0] raw;
    bldc_pwm_10khz #(.FROZEN_CFG(1),.LEG_CANCEL(1)) dut (
        .clk_motor_i(clk),.rst_motor_ni(rst_n),.start_i(start),.stop_i(1'b0),
        .break_async_i(1'b0),.clear_trip_i(clear),.cfg_valid_i(cfg),
        .cfg_ready_o(ready),.cfg_applied_o(applied),.cfg_rejected_o(rejected),
        .rate_code_i(k),.align_i(mode),.ccr_u_i(17'd0),.ccr_v_i(span>>1),.ccr_w_i(span),
        .dead_ticks_i(12'd30),.sync_rect_i(1'b1),.phase_cmd_i(6'b00_11_01),
        .running_o(running),.count_o(count),.count_down_o(down),.period_evt_o(period),
        .count_step_o(step),.pwm_raw_o(raw),.cancel_i(3'b0));
    integer codes[0:12];
    integer m,j,t,k0,pos,refcnt,n,ticks=0,frames=0,gaps=0;
    reg refdown,refpwm;
    initial begin
        codes[0]=2500; codes[1]=2501; codes[2]=4999; codes[3]=5000;
        codes[4]=3333; codes[5]=3750; codes[6]=4095; codes[7]=4096;
        codes[8]=4097; codes[9]=4901; codes[10]=2711; codes[11]=3125; codes[12]=2500;
        for(m=0;m<3;m=m+1) begin
            rst_n=0;cfg=0;start=0;mode=m;k=codes[0];
            repeat(4) @(negedge clk); rst_n=1; repeat(5) @(negedge clk);
            clear=1; @(negedge clk);clear=0;cfg=1;
            @(negedge clk);
            if(!applied||rejected) $fatal(1,"initial load");
            cfg=0; start=1; @(negedge clk); start=0;
            for(j=0;j<12;j=j+1) begin
                k0=codes[j]; n=(m==2)?k0:2*k0;
                k=codes[j+1];
                for(t=0;t<10000;t=t+1) begin
                    pos=t*k0/5000;
                    refdown=(m==1)||(m==2 && pos>=k0);
                    refcnt=(m==1)?n-1-pos:(m==2 && refdown)?2*k0-pos:pos;
                    refpwm=(m==2 && refdown)?(refcnt<=n/2):(refcnt<n/2);
                    if(running!==1 || count!==refcnt[15:0] || down!==refdown ||
                       raw!=={1'b1,refpwm,1'b0} || step!==((t+1)*k0/5000!=pos) ||
                       ready!==(t==9999) || dut.last_slot_q!==(pos==2*k0-1))
                        $fatal(1,"K=%0d mode=%0d t=%0d pos=%0d count=%0d raw=%b step=%b",k0,m,t,pos,count,raw,step);
                    if (!step) gaps=gaps+1;
                    cfg=t>=51;
                    @(negedge clk);ticks=ticks+1;
                    if (period!==(t==9999) || applied!==(t==9999) || rejected!==0)
                        $fatal(1,"load or period K=%0d mode=%0d t=%0d",k0,m,t);
                end
                frames=frames+1;
                cfg=0;
            end
        end
        $display("PASS SLOT frames=%0d ticks=%0d skipped=%0d alignments=3 duties=0/half/full",frames,ticks,gaps);
        $finish;
    end
    initial #4000000 $fatal(1,"timeout");
endmodule
`default_nettype wire

