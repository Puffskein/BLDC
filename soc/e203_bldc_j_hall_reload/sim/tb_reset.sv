`timescale 1ns/1ps
`default_nettype none
module tb_reset;
    `include "master.svh"
    integer k, before_reset;
    task automatic recovered;
        begin
            repeat(14) @(negedge b);
            check_reg(ID,32'h424c4402); check_reg(STATUS,1);
            check_reg(FLAGS,0); check_reg(RESULT,0); check_reg(SEQ,0); check_reg(APPLIED,0);
            check_reg(STATE,0); check_reg(CAUSES,0); check_reg(RATE,0); check_reg(ARG,0);
            if ({hi,lo,irq,dut.m_stop_req,dut.m_stop_ack}!==0 ||
                !dut.u_core.pwm_trip || dut.u_core.running || dut.u_core.configured_q)
                $fatal(1,"retained state");
            command(START,0,6);
            command(CLEAR_FAULT,1,0); defaults(); commit_cfg(0);
            check_reg(SEQ,'h00010001); check_reg(APPLIED,1);
            command(IRQ_MASK,2,0);
            start_uv();
            if (!irq) $fatal(1,"IRQ failed after recovery");
        end
    endtask
    task automatic assert_reset(input integer kind);
        begin
            #1;
            case(kind)
                0: rst=0;
                1: mrst=0;
                2: safe=0;
            endcase
            #1;
            if ({dut.rst_b_n,dut.rst_m_n,hi,lo,irq}!==0) $fatal(1,"reset did not propagate");
        end
    endtask
    task automatic resume_reset(input integer kind);
        begin
            #1;
            case(kind)
                0: rst=1;
                1: mrst=1;
                2: safe=1;
            endcase
        end
    endtask
    initial begin
        if ($test$plusargs("dump")) begin
            $dumpfile("reset.vcd");
            $dumpvars(0,b,m,rst,mrst,safe,hi,lo,irq,men,ben,
                dut.rst_b_n,dut.rst_m_n,dut.link_up,dut.s_cfg_valid,dut.s_stop_req,
                dut.u_regs.cfg_busy,dut.u_core.running,dut.u_regs.accept_seq);
        end
        boot(); recovered();
        // A short reset of either endpoint (or safety loss) must flush
        // the in-flight payload, even if the other clock has stopped.
        for(k=0;k<3;k=k+1) begin
            wr(FLAGS,255); @(negedge m); men=0;
            wr(COMMIT,1); wr(ARG,123); wr(CMD,IRQ_MASK); wr(SNAP_REQ,1); wr(STOP,1);
            check_reg(FLAGS,0); before_reset=cfg_tx;
            assert_reset(k); resume_reset(k);
            repeat(6) @(negedge b);
            check_reg(STATUS,0); check_reg(ID,32'h424c4402);
            xfer(0,BASE+ARG,'hffff,15,1,2); xfer(1,BASE+SEQ,0,15,1,1);
            if (dut.rst_m_n || dut.link_up || dut.s_stop_req) $fatal(1,"premature link");
            men=1; recovered();
            if(cfg_tx!=before_reset+1) $fatal(1,"replayed command after reset");
        end
        $display("PASS all requests pending, stopped motor, short bus/motor/safety resets");
        for(k=0;k<3;k=k+1) begin
            // Under load the real PWM waits for frame end. Interrupt it.
            wr(FLAGS,255); wr(RATE,4000); wr(U,5000); wr(COMMIT,1);
            wait(dut.u_core.cfg_pending_q===1'b1);
            assert_reset(k); repeat(3) @(negedge b); resume_reset(k);
            recovered();
        end
        $display("PASS one-sided reset during real frame wait");
        for(k=0;k<3;k=k+1) begin
            // Freeze bus before the acknowledgment can return to software.
            wr(FLAGS,255); wr(SNAP_REQ,1); ben=0;
            wait(dut.u_cdc.u_snap.ack_q===1'b1);
            assert_reset(k); repeat(4) @(negedge m); resume_reset(k);
            repeat(12) @(negedge m);
            if(dut.rst_b_n || dut.link_up || irq || {hi,lo}!==0) $fatal(1,"stopped bus state");
            ben=1; recovered();
        end
        $display("PASS stopped bus, reset during reverse ACK, no stale SNAP");
        // Stall a read across each reset. Preserve the response whenever
        // the original bus master has not itself been reset.
        for(k=0;k<3;k=k+1) begin
            wr(ARG,32'habcdf123);
            @(negedge b); a=BASE+ARG; rd=1; cv=1; rr=0;
            @(posedge b); if(!cr) $fatal(1,"stall precondition");
            @(negedge b); cv=0; assert_reset(k);
            repeat(3) begin
                @(negedge b);
                if(k==0 && (rv || cr)) $fatal(1,"bus reset did not cancel");
                if(k!=0 && (rv!==1 || cr!==0 || err || data!==32'habcdf123))
                    $fatal(1,"lost stalled response on link-only reset");
            end
            if(k!=0) begin rr=1; @(negedge b); rr=0; end
            resume_reset(k); recovered();
        end
        if (cancelled!=1) $fatal(1,"wrong cancellation count");
        // Reset in the last mailbox state (request low, acknowledgment draining).
        wr(FLAGS,255); wr(ARG,0); wr(CMD,IRQ_MASK);
        wait(dut.u_cdc.u_cmd.state_q==2'd2);
        assert_reset(1); #17; resume_reset(1); recovered();
        transact(STOP,1,8);
        finish_test();
        $display("PASS reset offset_ps=%0d cases=13 recoveries=14",offset);
        $finish;
    end
endmodule
`default_nettype wire
