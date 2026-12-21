`timescale 1ns/1ps
`default_nettype none
// Peripheral-only collision tests. The ICB master and clocks come from d01fe7a.
module tb_joint;
    `include "master.svh"
    integer old_cfg, old_cmd;
    reg block_drive = 0;
    always @(hi or lo or block_drive)
        if (block_drive && {hi,lo} !== 6'b0) $fatal(1,"unexpected drive during recovery");

    // A short digital pulse either side of the PWM application edge F.
    // This is a sequencing test, not a physical pulse width specification.
    // A local trip has a finite synchronization time. A pulse well
    // before F must abort; closer pulses can close outputs before the
    // synchronized trip reaches the core. Report actual applied state.
    task automatic near_frame(input integer delta_ns, input bit applied);
        begin
            wr(FLAGS,255); wr(RATE,4000); wr(U,5000);
            wr(COMMIT,1);
            // K=5000, left-aligned, one count per cycle. At count 9996
            // the next frame edge is exactly four clock periods away.
            wait(dut.u_core.u_pwm.count_o===16'd9996);
            #(40+delta_ns);
            brake=1;
            #1; block_drive=1;
            #1; brake=0;
            wait_flag(1);
            check_reg(RESULT,applied ? 0 : 4);
            check_reg(APPLIED,applied ? 2 : 1);
            if (dut.u_core.u_pwm.rate_q !== (applied ? 4000 : 5000) ||
                dut.u_core.fault_q[0]!==1 || irq!==1 || dut.u_core.running!==0)
                $fatal(1,"application or shutdown mismatch");
            $display("PASS C Break delta_from_F_ns=%0d K=%0d APPLIED=%0d fault=1 run=0",
                     delta_ns,dut.u_core.u_pwm.rate_q,r);
        end
    endtask

    initial begin
        boot();
        command(CLEAR_FAULT,1,0);
        defaults();
        commit_cfg(0);
        command(IRQ_MASK,4,0);
        start_uv();
        command(CLEAR_IRQ,127,0);
        // The new configuration has reached the core and awaits a PWM boundary.
        wr(FLAGS,255);
        wr(RATE,4000);
        wr(U,5000);
        old_cfg=cfg_tx;
        old_cmd=cmd_tx;
        wr(COMMIT,1);
        wait(dut.u_core.cfg_pending_q===1'b1);
        @(negedge m); men=0;
        if ({hi,lo}!==6'b001010) $fatal(1,"expected active UV before Break");
        #2; brake=1; #1; block_drive=1;
        if ({hi,lo}!==0) $fatal(1,"Break waited for a clock");
        wr(ARG,0); wr(CMD,START); wr(STOP,1);
        men=1;
        wait_flag(11);
        check_reg(FLAGS,11);
        check_reg(RESULT,32'h44);
        check_reg(SEQ,32'h00020002);
        check_reg(APPLIED,1);
        if (cfg_tx!=old_cfg+1 || cmd_tx!=old_cmd+1 || dut.u_core.u_pwm.rate_q!==5000 ||
            dut.u_core.fault_q[0]!==1 || dut.u_core.pending_q[2]!==1 || irq!==1)
            $fatal(1,"STOP drain or fault recording");
        command(CLEAR_IRQ,4,0);
        if (irq!==0 || dut.u_core.fault_q[0]!==1) $fatal(1,"IRQ clear lost the fault");
        command(CLEAR_FAULT,1,6);
        command(START,0,6);
        $display("PASS A Break + pending CFG + queued START + STOP, RESULT=44 APPLIED=1, IRQ cleared alone");

        // Keep Break asserted. Reset only the motor side with two new transactions in flight.
        wr(FLAGS,255);
        @(negedge m); men=0;
        old_cfg=cfg_tx;
        old_cmd=cmd_tx;
        wr(COMMIT,1); wr(ARG,0); wr(CMD,START);
        if (flight[1:0]!==2'b11) $fatal(1,"expected CFG and CMD in flight before reset");
        #1; mrst=0; #3; mrst=1;
        repeat(5) @(negedge b);
        if ({dut.rst_m_n,dut.link_up,irq}!==0) $fatal(1,"link released without motor clock");
        men=1;
        repeat(15) @(negedge b);
        check_reg(STATUS,1);
        check_reg(SEQ,0);
        check_reg(APPLIED,0);
        check_reg(FLAGS,0);
        if (cfg_tx!=old_cfg || cmd_tx!=old_cmd) $fatal(1,"old transaction replayed");
        if (dut.u_core.fault_q[0]!==1 || dut.u_core.pending_q[2]!==1 || irq!==0)
            $fatal(1,"held Break not recorded after reset, or mask not reset");
        command(IRQ_MASK,4,0);
        if (irq!==1) $fatal(1,"lost held Break after interrupt re-enable");
        command(CLEAR_FAULT,1,6);
        brake=0;
        repeat(6) @(negedge m);
        command(CLEAR_IRQ,4,0);
        command(CLEAR_FAULT,1,0);
        if (irq!==0 || dut.u_core.fault_q[0]!==0 || dut.u_core.running!==0)
            $fatal(1,"invalid recovery");
        command(START,0,5);
        $display("PASS B motor reset + held Break, no replay, fault re-latched, IRQ after unmask, no auto-run");

        // Require evidence that the design can be deliberately restarted.
        defaults(); commit_cfg(0);
        if (dut.u_core.running!==0) $fatal(1,"config restarted drive");
        block_drive=0;
        start_uv();
        near_frame(-33,0);
        // Reset the peripheral to give both boundary cases the same initial state.
        boot();
        command(CLEAR_FAULT,1,0);
        defaults(); commit_cfg(0);
        command(IRQ_MASK,4,0);
        block_drive=0;
        start_uv();
        near_frame(-3,1);
        boot();
        command(CLEAR_FAULT,1,0);
        defaults(); commit_cfg(0);
        command(IRQ_MASK,4,0);
        block_drive=0;
        start_uv();
        near_frame(2,1);
        finish_test();
        $display("PASS joint offset_ps=%0d",offset);
        $finish;
    end
endmodule
`default_nettype wire
