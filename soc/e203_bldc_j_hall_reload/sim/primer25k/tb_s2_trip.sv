`timescale 1ns/1ps
`default_nettype none
module tb_s2_trip;
    `define CHECK_S2_INPUT
    `include "master.svh"
    `undef CHECK_S2_INPUT
    reg locked=0;
    always @(hi or lo) if (locked && {hi,lo}!==0) $fatal(1,"restart glitch after S2");
    initial begin
        boot();
        command(CLEAR_FAULT,1,0);
        defaults(); commit_cfg(0);
        command(IRQ_MASK,4,0);
        start_uv();
        @(negedge m); men=0; // stop motor clock while two phases are active
        @(negedge b); ben=0; // also stop CPU bus
        #1.2; brake=1; #0.1;
        if ({hi,lo}!==0 || !trip_wire || dut.u_core.u_pwm.fast_armed_q!==0 || dut.u_core.running!==1)
            $fatal(1,"S2 waited for a clock");
        locked=1;
        #2; brake=0; #4; brake=1; #30;
        men=1; ben=1;
        @(posedge m); #0.1;
        if (dut.u_core.break_sync!==0 || dut.u_core.running!==1) $fatal(1,"premature slow trip");
        @(posedge m); #0.1;
        if (dut.u_core.break_sync!==1 || dut.u_core.running!==0) $fatal(1,"missing synchronized trip");
        repeat (10) @(posedge b);
        snapshot();
        if (state[24:21]!==4'b1100 || !causes[2] || !irq)
            $fatal(1,"Break reason or IRQ lost: state=%h causes=%h",state,causes);
        command(CLEAR_FAULT,1,6);
        command(START,0,6);
        // Removing the raw input and clearing the event cannot clear the fault.
        brake=0;
        repeat(12) @(posedge m);
        command(CLEAR_IRQ,4,0);
        snapshot();
        if (state[24:21]!==4'b1100 || causes[2] || irq)
            $fatal(1,"IRQ clear changed fault");
        command(START,0,6);
        command(CLEAR_FAULT,1,0);
        command(START,0,8); // a new sector is required even after fault clear
        if ({hi,lo}!==0) $fatal(1,"clear restarted bridge");
        locked=0;
        start_uv();
        // A complete pulse between successive motor edges must also latch.
        @(negedge m); #1; brake=1; #1; brake=0; #0.1;
        if ({hi,lo}!==0) $fatal(1,"short S2 lost");
        locked=1;
        snapshot();
        if (state[24:21]!==4'b1100 || !causes[2] || !irq) $fatal(1,"short S2 not latched");
        finish_test();
        $display("PASS S2 trip both clocks stopped, bounce, held, IRQ, clear, explicit restart, short pulse");
        $finish;
    end
endmodule
`default_nettype wire
