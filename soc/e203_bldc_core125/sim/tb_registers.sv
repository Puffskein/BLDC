`timescale 1ns/1ps
`default_nettype none
module tb_registers;
    `include "master.svh"
    reg [102:0] pattern,seen;
    integer i,j,initial_count;
    reg [31:0] value;
    initial begin
        boot();
        for(i=0;i<16;i=i+1) begin
            wr(ARG,32'h01234567);
            xfer(0,BASE+ARG,32'hfedcba98,i[3:0],0,i%4);
            value=32'h01234567;
            for(j=0;j<4;j=j+1) if(i[j]) value[8*j +: 8]=~value[8*j +: 8];
            check_reg(ARG,value);
        end
        for(i=1;i<=3;i=i+1) begin
            xfer(1,BASE+ARG+i,0,15,1,1); xfer(0,BASE+ARG+i,0,15,1,2);
        end
        xfer(1,BASE+4096,0,15,1,3); xfer(0,BASE-4096+ARG,0,15,1,0);
        xfer(1,BASE+'hffc,0,15,1,0); xfer(1,BASE+'h054,0,0,1,0);
        xfer(1,BASE+COMMIT,0,15,1,0); xfer(0,BASE+STATE,1,15,1,0);
        xfer(0,BASE+CMD,8,15,1,0); xfer(0,BASE+CMD,6,15,1,0);
        xfer(0,BASE+RATE,32'h270f0000,15,1,0); // old PSC/ARR
        xfer(0,BASE+U,'h20000,15,1,0); xfer(0,BASE+MODE,'h1000,15,1,0);
        xfer(0,BASE+HALL_CFG,'h1000000,15,1,0);
        xfer(0,BASE+COMMIT,1,0,0,0); xfer(0,BASE+CMD,0,0,0,0);
        xfer(0,BASE+SNAP_REQ,1,0,0,0); xfer(0,BASE+STOP,1,0,0,0);
        check_reg(ARG,32'hfedcba98); check_reg(FLAGS,0); check_reg(SEQ,0);
        if(cfg_tx || snap_tx || cmd_tx || dut.s_stop_req) $fatal(1,"spurious trigger");
        // Leave VALID high: first read held under backpressure, then
        // replace a consumed response with a new response on each edge.
        @(negedge b); cv=1; rd=1; rr=0; a=BASE+ID;
        @(negedge b); if(!rv || cr || data!==32'h424c4402) $fatal(1,"stall");
        a=BASE+ARG;
        repeat(4) begin @(negedge b); if(cr || data!==32'h424c4402) $fatal(1,"overwrite"); end
        rr=1;
        @(negedge b); if(!cr || !rv || data!==32'hfedcba98) $fatal(1,"replace");
        a=BASE+RATE; @(negedge b); if(!rv || data!==0) $fatal(1,"replace K");
        cv=0; @(negedge b); rr=0; if(rv) $fatal(1,"duplicate");
        $display("PASS 16 byte masks, invalid accesses, legacy RATE, held valid, response replacement");
        // Check every config bit on a real transaction, intentionally using
        // invalid values. Do not allow them to arm the motor or increment APPLIED.
        command(CLEAR_FAULT,1,0);
        seen=0;
        for(i=0;i<103;i=i+1) begin
            pattern=103'b1<<i;
            wr(RATE,pattern[12:0]); wr(U,pattern[29:13]); wr(V,pattern[46:30]); wr(W,pattern[63:47]);
            wr(MODE,{pattern[94],pattern[77:76],4'b0,pattern[75:64]});
            wr(HALL_CFG,{pattern[102:95],pattern[93:78]});
            wr(FLAGS,'h11); wr(COMMIT,1);
            if (dut.s_cfg_data!==pattern || dut.m_cfg_data!==pattern) $fatal(1,"pack bit %0d",i);
            wait_flag(1); read_reg(RESULT);
            if (r[3:0]!==((i<95)?1:7)) $fatal(1,"one-hot result %0d",i);
            seen=seen|dut.m_cfg_data;
        end
        if (&seen!==1 || cfg_tx!=103) $fatal(1,"missing bit");
        check_reg(SEQ,'h00670067); check_reg(APPLIED,0);
        // Check the high fields also drive the real Hall/PWM endpoint.
        defaults(); wr(RATE,3333); wr(U,3021); wr(V,1222); wr(W,123);
        wr(HALL_CFG,'h007e0102); wr(MODE,'h0006010b); commit_cfg(0);
        if (dut.u_core.u_pwm.rate_q!==3333 || dut.u_core.u_pwm.align_q!==2 ||
            dut.u_core.u_pwm.dead_q!==267 || !dut.u_core.u_pwm.sync_rect_q ||
            dut.u_core.u_hall.filter_ticks_q!==258 || dut.u_core.u_hall.valid_mask_q!=='h7e)
            $fatal(1,"upper fields");
        check_reg(APPLIED,104);
        $display("PASS all 103 bits, error results, applied sequence and high fields");
        // W1C on the precise rising edge when the completion is seen by regs.
        wr(FLAGS,255); wr(ARG,0); wr(CMD,IRQ_MASK);
        wait(dut.s_cmd_done); xfer(0,BASE+FLAGS,2,1,0,1);
        check_reg(FLAGS,2);
        wr(FLAGS,2); check_reg(FLAGS,0);
        // Busy reject and completion on one bus edge are both observable.
        initial_count=cmd_tx;
        wr(CMD,IRQ_MASK); wait(dut.s_cmd_done);
        xfer(0,BASE+CMD,SW_FAULT,1,0,0);
        check_reg(FLAGS,'h22);
        if(cmd_tx!=initial_count+1 || dut.u_core.fault_q!=0) $fatal(1,"busy replay");
        finish_test();
        $display("PASS registers W1C races, reject+done, bitwalk=103");
        $finish;
    end
endmodule
`default_nettype wire
