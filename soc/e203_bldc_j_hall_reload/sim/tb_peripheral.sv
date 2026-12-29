`timescale 1ns/1ps
`default_nettype none
module tb_peripheral;
    `include "master.svh"
    integer start_edge, origin, old_cfg;
    reg [31:0] old_state;
    reg [102:0] expected;
    // Count only the real frame pulses from the integrated K timer.
    always @(posedge dut.u_core.running) start_edge=cycles;
    initial begin
        if ($test$plusargs("dump")) begin
            $dumpfile("peripheral.vcd");
            $dumpvars(0,b,m,a,cv,cr,rv,rr,rd,wd,err,data,irq,hall,hi,lo,brake,
                dut.s_cfg_valid,dut.s_cfg_done,dut.m_cfg_valid,dut.m_cfg_ready,dut.m_cfg_done,
                dut.s_cfg_data,dut.s_cmd_valid,dut.s_cmd_done,dut.m_cmd_valid,dut.irq_motor,
                dut.s_snap_done,dut.s_snap_data,dut.u_core.pending_q,dut.u_core.fault_q,
                dut.u_core.u_pwm.rate_q,dut.u_core.running,dut.u_core.period_evt,
                dut.u_regs.cfg_busy,dut.u_regs.accept_seq,dut.u_regs.applied_seq,
                dut.u_core.ticks,dut.u_core.seq,dut.u_core.phase_valid_q,
                dut.s_stop_req,dut.m_stop_req,dut.m_stop_ack,dut.s_stop_ack,dut.u_regs.stopping,
                dut.u_cdc.u_cfg.req_q,dut.u_cdc.u_cfg.req_sync,dut.u_cdc.u_cfg.ack_q,
                dut.u_cdc.u_cfg.ack_sync,dut.u_regs.flags);
        end
        boot();
        command(START,0,6);
        command(CLEAR_FAULT,1,0);
        defaults(); commit_cfg(0);
        check_reg(SEQ,'h00010001); check_reg(APPLIED,1);
        snapshot();
        if(state!==32'h00190001 || causes!=2 || ticks!=0 || speed!=0 || irq)
            $fatal(1,"initial state=%h causes=%h",state,causes);
        command(IRQ_MASK,7'h7f,0);
        if(!irq) $fatal(1,"unmask did not deliver pending");
        command(CLEAR_IRQ,2,0);
        if(irq) $fatal(1,"mask/IRQ ack");
        start_uv();
        $display("PASS boot, protected START, CFG, masked Hall, SET_PHASE and logical outputs");
        // This update waits for a real frame. Edit the shadows, try a busy
        // commit and take a concurrent snapshot before the transfer completes.
        wr(FLAGS,'hff); wr(RATE,3750); wr(U,7500); wr(V,4001); wr(W,309);
        wr(COMMIT,1);
        expected={8'h7e,1'b0,16'd4,2'd0,12'd3,17'd309,17'd4001,17'd7500,13'd3750};
        check_reg(SEQ,'h00010002); check_reg(APPLIED,1);
        read_reg(STATUS); if(!r[1] || !r[6]) $fatal(1,"busy/applied handoff");
        wr(RATE,2500); wr(U,7); wr(COMMIT,1);
        read_reg(FLAGS); if (!r[4] || r[0]) $fatal(1,"missing busy reject");
        snapshot(); if(!state[21] || !state[22]) $fatal(1,"snapshot during CFG");
        if (dut.s_cfg_data!==expected || dut.u_core.u_pwm.rate_q!=5000)
            $fatal(1,"premature apply or shadow leak");
        check_reg(SEQ,'h00010002); check_reg(RATE,2500);
        @(posedge dut.u_core.period_evt); #1;
        if(cycles-start_edge!=10000 || dut.u_core.u_pwm.rate_q!==3750 ||
           dut.u_core.u_pwm.compare.ccr_u_q!==7500 ||
           dut.u_core.u_pwm.compare.ccr_v_q!==4001 ||
           dut.u_core.u_pwm.compare.ccr_w_q!==309 || dut.u_regs.applied_seq!=1)
            $fatal(1,"bad boundary or acknowledged early: delta %0d",cycles-start_edge);
        origin=cycles;
        wait_flag(1); check_reg(SEQ,'h00020002); check_reg(APPLIED,2);
        snapshot(); if (causes!==1 || !irq || state[15:0]!=1) $fatal(1,"period IRQ");
        command(CLEAR_IRQ,1,0);
        if (irq) $fatal(1,"IRQ stayed high");
        @(posedge dut.u_core.period_evt); #1;
        if(cycles-origin!=10000) $fatal(1,"K changed carrier");
        wait(irq===1); command(CLEAR_IRQ,1,0);
        $display("PASS K=5000->3750 at frame boundary, 2 x 10000 clocks, freeze, busy and IRQ");

        // Check invalid submissions preserve the active result and sequence.
        wr(HALL_CFG,'h007e0005); commit_cfg(3); check_reg(APPLIED,2);
        check_reg(SEQ,'h00030003); wr(HALL_CFG,'h007e0004);
        if (!dut.u_core.running || dut.u_core.u_pwm.rate_q!=3750) $fatal(1,"bad update");
        snapshot(); old_state=state;
        @(negedge m); hall=3;
        repeat(120) @(negedge m); hall=2;
        repeat(9) @(negedge m);
        if ({hi,lo}!==0 || !irq || dut.u_core.ticks!==120) $fatal(1,"Hall response");
        command(CLEAR_IRQ,2,0); if (!irq) $fatal(1,"old clear ate update");
        command(SET_PHASE,{7'b0,old_state[15:0],old_state[18:16],6'b11_00_01},8);
        snapshot();
        if ((causes&66)!==66 || ticks!==120 || speed!==1 || state[18:0]!==19'h20003)
            $fatal(1,"seq/Hall/ticks=%h/%h/%h",state,causes,ticks);
        old_state=state;
        // The four words must stay frozen even if the Hall pins change.
        @(negedge m); hall=6;
        repeat(12) @(negedge m);
        check_reg(STATE,old_state); check_reg(CAUSES,causes); check_reg(TICKS,120);
        check_reg(SPEED,1); command(CLEAR_IRQ,66,0);
        if (!irq) $fatal(1,"stale W1C");
        snapshot();
        if (state[18:0]!==19'h60004 || causes!==2) $fatal(1,"fresh Hall required");
        command(CLEAR_IRQ,2,0); if(irq) $fatal(1,"new W1C failed");
        command(SET_PHASE,{7'b0,state[15:0],state[18:16],6'b11_00_01},0);
        if ({hi,lo}!==6'b001100) $fatal(1,"phase not restored");
        $display("PASS atomic SNAP, 120-tick speed, old clear protection and phase recovery");
        // Suspend the motor clock after the config reaches the core.
        wr(FLAGS,'hff); wr(COMMIT,1);
        wait(dut.u_core.cfg_pending_q); @(negedge m); men=0;
        if ({hi,lo}===0) $fatal(1,"expected active gates");
        #2; brake=1; #1;
        if({hi,lo}!==0) $fatal(1,"Break waited for clock");
        #2 brake=0; repeat(4) @(negedge b);
        if({hi,lo}!==0) $fatal(1,"auto-restart");
        men=1; wait_flag(1); read_reg(RESULT);
        if(r[3:0]!==4) $fatal(1,"CFG survived Break");
        snapshot();
        if(!state[24] || !state[23] || state[21] || !causes[2] || !irq)
            $fatal(1,"Break state %h pending %h",state,causes);
        command(CLEAR_IRQ,127,0); snapshot();
        if (irq || !state[24]) $fatal(1,"W1C changed fault");
        command(CLEAR_FAULT,1,0);
        command(START,0,5);
        $display("PASS stopped-clock Break cancels pending config, clear and restart interlock");

        // Hold all reverse paths. Write interleaved requests then STOP.
        wr(FLAGS,255); @(negedge m); men=0; old_cfg=cfg_tx;
        wr(COMMIT,1); wr(ARG,31); wr(CMD,IRQ_MASK); wr(ARG,99);
        wr(SNAP_REQ,1); wr(STOP,1);
        read_reg(STATUS); if (r[5:1]!==5'b01111) $fatal(1,"outstanding status %h",r);
        check_reg(STATE,0);
        wr(COMMIT,1); wr(CMD,SW_FAULT); wr(SNAP_REQ,1); wr(STOP,1);
        check_reg(FLAGS,'hf0);
        if(dut.s_cmd_arg!==31 || dut.s_cmd_opcode!==IRQ_MASK || !dut.s_stop_req)
            $fatal(1,"command thawed");
        men=1; wait_flag(15); check_reg(FLAGS,'hff);
        check_reg(RESULT,'h44);
        if(cfg_tx!=old_cfg+1 || dut.s_stop_req || dut.s_stop_ack || dut.u_core.running)
            $fatal(1,"STOP did not drain exactly once");
        check_reg(APPLIED,2);
        wr(FLAGS,'hff); check_reg(FLAGS,0);
        $display("PASS simultaneous outstanding mailboxes; STOP drain, rejects and link reuse");
        hall=1; defaults(); commit_cfg(0); start_uv();
        transact(STOP,1,8); snapshot();
        if(state[22:21]!==0 || {hi,lo}!==0) $fatal(1,"running STOP");
        finish_test();
        $display("PASS peripheral offset_ps=%0d frames=%0d",offset,frames);
        $finish;
    end
endmodule
`default_nettype wire
