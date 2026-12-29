`timescale 1ns/1ps
`default_nettype none
module tb_apply_banks;
    `include "master.svh"
    integer i,k,mode,u,v,w,dt,s,limit,arr;
    task automatic check_banks;
        begin
            arr=(mode==2)?k:(2*k-1);
            if (dut.u_core.u_pwm.rate_q!==k[12:0] || dut.u_core.u_pwm.skip_q!==(5000-k) ||
                dut.u_core.u_pwm.arr_q!==arr[15:0] || dut.u_core.u_pwm.align_q!==mode[1:0] ||
                dut.u_core.u_pwm.dead_q!==dt[11:0] || dut.u_core.u_pwm.sync_rect_q!==s[0] ||
                dut.u_core.u_pwm.compare.sync_rect_q!==s[0] ||
                dut.u_core.u_pwm.compare.ccr_u_q!==u[16:0] ||
                dut.u_core.u_pwm.compare.ccr_v_q!==v[16:0] ||
                dut.u_core.u_pwm.compare.ccr_w_q!==w[16:0]) $fatal(1,"incorrect active configuration at i=%0d",i);
        end
    endtask
    task automatic submit;
        begin
            wr(RATE,k); wr(U,u); wr(V,v); wr(W,w); wr(MODE,(s<<18)|(mode<<16)|dt);
            commit_cfg(0); check_banks();
        end
    endtask
    initial begin
        boot(); command(CLEAR_FAULT,1,0); defaults();
        for(i=0;i<30;i=i+1) begin
            k=(i%3==0)?2500:(i%3==1)?3751:5000; mode=(i/3)%3; s=i%2;
            dt=(i%2==0)?3:4095; limit=(mode==2)?k:2*k;
            u=(i%2==0)?0:limit; v=(i*151)%limit; w=limit-v;
            submit();
            wr(V,limit+1); commit_cfg(1); check_banks();
        end
        // Change just one bank at a time, repeat a word, then change all
        // runtime-programmable fields while the carrier is running.
        k=5000; mode=0; s=0; dt=3; u=10000; v=4000; w=0; submit();
        u=9000; submit(); v=521; submit(); w=851; submit();
        dt=41; submit(); s=1; submit(); submit();
        start_uv();
        for(i=0;i<5;i=i+1) begin
            k=2500+417*i; u=k; v=k+99; w=2*k-i;
            submit();
        end
        wr(MODE,(s<<18)|42); commit_cfg(1); check_banks();
        finish_test();
        $display("PASS apply banks all-field, isolated, repeated, invalid and running commits");
        $finish;
    end
endmodule
`default_nettype wire
