`timescale 1ns/1ps
`default_nettype none
// Check old/new reload arithmetic and final-edge vetoes against both the
// original H logic and a separate counter/bias specification.
module tb_reload_select #(parameter integer FROZEN = 1);
    reg m=0,reset_n=1,clear=0,start=0,stop=0,valid=0,brake=0;
    reg [12:0] k=5000;
    reg [1:0] mode=0;
    reg [16:0] u=25;
    reg [11:0] dead=3;
    wire [2:0] hi,lo,h_hi,h_lo;
    integer ticks=0,frames=0,accepted=0,rejected=0,old_at_frame=0,late_veto=0;
    integer a,i,jj,t,old_k,old_m,next_k;
    `define PORTS .clk_motor_i(m),.rst_motor_ni(reset_n),.clear_trip_i(clear),.start_i(start), \
        .stop_i(stop),.cfg_valid_i(valid),.break_async_i(brake),.rate_code_i(k),.align_i(mode), \
        .ccr_u_i(u),.ccr_v_i(17'd1),.ccr_w_i(17'd0),.dead_ticks_i(dead),.sync_rect_i(1'b0), \
        .phase_cmd_i(6'b00_11_01),.cancel_i(3'b0)
    bldc_pwm_10khz #(.FROZEN_CFG(FROZEN)) j(`PORTS,.hi_drive_o(hi),.lo_drive_o(lo));
    bldc_pwm_10khz_ref #(.FROZEN_CFG(FROZEN)) h(`PORTS,.hi_drive_o(h_hi),.lo_drive_o(h_lo));
    `undef PORTS
    `define OBS(D) {D.count_o,D.count_down_o,D.biased_q,D.last_slot_q,D.period_evt_o, \
        D.running_o,D.trip_o,D.cfg_ready_o,D.cfg_applied_o,D.cfg_rejected_o,D.apply,D.rate_q, \
        D.arr_q,D.align_q,D.skip_q,D.bank_apply,D.pwm_raw_o,D.count_step_o,D.configured_q}
    task automatic verify;
        begin
            if(`OBS(j)!==`OBS(h) || {hi,lo}!=={h_hi,h_lo}) $fatal(1,"H/J divergence t=%t",$time);
            if(j.reload_select!=={2{h.apply}} || (^j.reload_select)===1'bx)
                $fatal(1,"partial/early timer selection at %t",$time);
            if((!reset_n || brake || stop) && {hi,lo}!==0) $fatal(1,"inhibit");
        end
    endtask
    task automatic tick;
        begin
            #1;verify();#4;m=1;#0.001;verify();#4.999;m=0;ticks=ticks+1;
            if(j.cfg_applied_o) accepted=accepted+1;
            if(j.cfg_rejected_o) rejected=rejected+1;
        end
    endtask
    task automatic expect_origin(input integer rate,input integer alignment);
        integer origin,delta;
        begin
            origin=(alignment==1)?(2*rate-1):0;
            delta=rate-5000;
            if(j.count_o!==origin[15:0] || j.count_down_o!==(alignment==1) ||
               j.biased_q!==delta[13:0] || j.rate_q!==rate[12:0] || j.align_q!==alignment[1:0])
                $fatal(1,"wrong origin rate=%0d align=%0d count=%0d bias=%h",rate,alignment,j.count_o,j.biased_q);
        end
    endtask
    task automatic initialize;
        begin
            reset_n=0;clear=0;start=0;valid=0;stop=0;brake=0;dead=3;u=25;
            #1;verify();repeat(3)tick(); reset_n=1;repeat(4)tick();
            clear=1;tick();clear=0;tick();
        end
    endtask
    initial begin
        initialize();
        // Idle updates. Direct mode must not reuse the preceding input.
        // Frozen mode gets the minimum one preparation edge per transaction.
        for(a=0;a<3;a=a+1) for(i=2500;i<=5000;i=i+1) begin
            k=i;mode=a;valid=0;u=25;
            if(FROZEN)tick();
            valid=1;tick();expect_origin(i,a);
            if(!j.cfg_applied_o) $fatal(1,"missing legal commit");
            valid=0;u=17'd10001;
            if(FROZEN)tick();
            valid=1;tick();expect_origin(i,a);
            if(!j.cfg_rejected_o) $fatal(1,"accepted excessive duty");
        end
        for(a=0;a<3;a=a+1) begin
            initialize(); mode=a; k=2501;old_k=2501;
            if(FROZEN)tick();
            valid=1;start=1;tick();expect_origin(2501,a);
            if(!j.running_o || !j.cfg_applied_o) $fatal(1,"simultaneous start");
            start=0;valid=0;
            for(jj=0;jj<5;jj=jj+1) begin
                next_k=jj==0?3751:jj==3?5000:3191;
                // Prepare at F-1. Change only at F for the direct interface.
                for(t=0;t<9999;t=t+1) begin
                    if(FROZEN && t==9998)begin
                        k=next_k;u=(jj==1)?10001:25;dead=(jj==2)?4:3;
                    end
                    tick();
                    if(j.period_evt_o || j.cfg_applied_o) $fatal(1,"early frame or update");
                end
                if(!j.frame_end) $fatal(1,"expected final step");
                k=next_k;u=(jj==1)?10001:25;dead=(jj==2)?4:3;
                valid=1;stop=(jj==4);
                tick();
                if(j.period_evt_o!==(jj!=4)) $fatal(1,"period/stop ordering");
                if(jj==0 || jj==3) begin
                    if(!j.cfg_applied_o) $fatal(1,"missing frame commit");
                    old_k=next_k;
                end else begin
                    if(!j.cfg_rejected_o) $fatal(1,"missing rejection");
                    old_at_frame=old_at_frame+1;
                end
                expect_origin(old_k,a);
                if(jj==4) begin
                    if(j.running_o) $fatal(1,"STOP lost");
                    late_veto=late_veto+1;
                end else frames=frames+1;
                valid=0; u=25; dead=3; stop=0;
            end
            // Stopped clock and asynchronous safety paths.
            brake=1;#0.001;verify();#21;brake=0;reset_n=0;#0.001;verify();
        end
        if(late_veto!=3 || old_at_frame!=9 || frames!=12) $fatal(1,"coverage");
        $display("PASS RELOAD frozen=%0d ticks=%0d accepted=%0d rejected=%0d boundaries=15 vetoes=%0d",FROZEN,ticks,accepted,rejected,old_at_frame);
        $finish;
    end
    `undef OBS
endmodule
`default_nettype wire
