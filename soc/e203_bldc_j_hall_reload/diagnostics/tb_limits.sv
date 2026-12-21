// Independent transaction-level oracle for the two parallel limit checks.
// Hold the mailbox payload for a complete clock before raising valid.
`timescale 1ns/1ps
`default_nettype none
module tb_limits;
    reg clk=0, rst_n=0, clear=0, valid=0, stop=0;
    reg [12:0] k=0;
    reg [1:0] mode=0;
    reg [16:0] u=0,v=0,w=0;
    wire ready,ok,reject;
    wire [15:0] count;
    always #5 clk=~clk;
    bldc_pwm_10khz #(.FROZEN_CFG(1),.LEG_CANCEL(1)) dut (
        .clk_motor_i(clk),.rst_motor_ni(rst_n),.start_i(1'b0),.stop_i(stop),
        .break_async_i(1'b0),.clear_trip_i(clear),.cfg_valid_i(valid),
        .cfg_ready_o(ready),.cfg_applied_o(ok),.cfg_rejected_o(reject),
        .rate_code_i(k),.align_i(mode),.ccr_u_i(u),.ccr_v_i(v),.ccr_w_i(w),
        .dead_ticks_i(12'd20),.sync_rect_i(1'b0),.phase_cmd_i(6'b0),
        .count_o(count),.cancel_i(3'b0));
    integer checked=0,accepted=0;
    integer reload=0,stored_k=5000;
    task automatic submit(input integer rate,align,axis,value,input reg veto);
        integer maxval;
        reg allow;
        begin
            k=rate; mode=align;u=0;v=0;w=0;
            case(axis) 0:u=value; 1:v=value; 2:w=value; endcase
            maxval=rate*(align==2 ? 1:2);
            allow=rate>=2500 && rate<=5000 && align<=2 && value<=maxval && !veto;
            @(negedge clk);valid=1;stop=veto;
            #0.2;
            if(ready!==1) $fatal(1,"stopped slave not ready");
            @(negedge clk);
            if(allow) begin
                reload=(align==1)?maxval-1:0;
                stored_k=rate;accepted=accepted+1;
            end
            if(ok!==allow || reject!==!allow || count!==reload[15:0] || dut.rate_q!==stored_k[12:0])
                $fatal(1,"bad K=%0d align=%0d leg=%0d value=%0d veto=%0d count=%0d",rate,align,axis,value,veto,count);
            valid=0;stop=0;checked=checked+1;
        end
    endtask
    integer i,m,p,cap;
    initial begin
        repeat(5) @(negedge clk);rst_n=1;repeat(5) @(negedge clk);
        clear=1;@(negedge clk);clear=0;
        for(i=2500;i<=5000;i=i+1) begin
            for(m=0;m<3;m=m+1) begin
                cap=(m==2)?i:2*i;
                for(p=0;p<3;p=p+1) begin
                    submit(i,m,p,cap,0);
                    submit(i,m,p,cap+1,0);
                    submit(i,m,p,131071,0);
                end
                submit(i,m,0,0,1);
            end
            submit(i,3,0,0,0);
        end
        for(i=0;i<=8191;i=i+1)
            if (i<2500 || i>5000) submit(i,0,0,0,0);
        if(accepted!=22509 || checked!=83222) $fatal(1,"coverage %0d %0d",accepted,checked);
        $display("PASS LIMITS checks=%0d accepted=%0d K=0..8191 axis=UVW",checked,accepted);
        $finish;
    end
    initial #2000000 $fatal(1,"timeout");
endmodule
`default_nettype wire

