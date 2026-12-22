`timescale 1ns/1ps
`default_nettype none
// ICB-level tests. Align commands at a motor clock falling edge without
// forcing any internal DUT signals. F is the edge which finishes a frame.
module tb_cmd_format;
    `include "master.svh"
    integer i, start_edge, target;
    reg [31:0] bad;
    always @(posedge dut.u_core.running) start_edge=cycles;
    task automatic at_edge(input integer tick, input [2:0] opcode);
        begin
            while (cycles < tick-4) @(negedge m);
            if (m!==0 || cycles!=tick-4) $fatal(1,"late stimulus");
            men=0;
            wr(CMD,opcode);
            wait(dut.u_cdc.u_cmd.req_q===1);
            #1; men=1;
            @(posedge dut.m_cmd_valid);
            @(posedge m);
            if (!dut.m_cmd_ready || dut.m_cmd_opcode!==opcode)
                $fatal(1,"missing command handshake");
        end
    endtask
    initial begin
        if ($test$plusargs("dump")) begin
            $dumpfile("cmd.vcd");
            $dumpvars(1,tb_cmd_format);
            $dumpvars(1,dut.u_core);
            $dumpvars(1,dut.u_core.u_pwm);
            $dumpvars(1,dut.u_regs);
        end
        boot();
        command(CLEAR_FAULT,1,0);
        defaults(); commit_cfg(0);
        for (i=0;i<6;i=i+1) begin
            bad=32'h4000_0000 | (i==SET_PHASE ? 13 : (i==IRQ_MASK ? 1 : 0));
            command(i[2:0],bad,1);
            check_reg(ARG,bad);
            if (dut.u_core.fault_q!==0 || dut.u_core.running!==0 ||
                dut.u_core.phase_valid_q!==0 || dut.u_core.enable_q!==0)
                $fatal(1,"invalid command took effect");
        end
        // Bit 24 belongs to the Hall sequence: mismatch, not a format error.
        for (i=0;i<64;i=i+1) begin
            case (i)
                'h0d,'h31,'h34,'h07,'h13,'h1c: command(SET_PHASE,32'h0100_0040|i,8);
                default: command(SET_PHASE,32'h0100_0040|i,1);
            endcase
        end
        command(SET_PHASE,32'h0200_004d,1);
        command(CLEAR_FAULT,16,1);
        command(SW_FAULT,1,1);
        command(START,1,1);
        command(IRQ_MASK,32'h8001,0);
        command(IRQ_MASK,32'h10000,1);
        command(CLEAR_IRQ,32'h10000,1);
        if (dut.u_core.enable_q!==1) $fatal(1,"mask overwritten");
        xfer(0,BASE+CMD,6,15,1,0);
        xfer(0,BASE+CMD,7,15,1,0);
        // ARG may change as soon as a command is queued. The original
        // command must still complete INVALID, unless STOP overrides it.
        for(i=0;i<2;i=i+1) begin
            wr(FLAGS,255);
            @(negedge m); men=0;
            wr(ARG,32'h8000_0000); wr(CMD,SW_FAULT); wr(ARG,0);
            if(i) wr(STOP,1);
            men=1;
            wait_flag(i?10:2);
            read_reg(RESULT);
            if (r[7:4]!==(i?4'd4:4'd1) || dut.u_core.fault_q!==0)
                $fatal(1,"lost frozen format or STOP priority");
        end
        start_uv();
        wr(FLAGS,255); wr(ARG,1);
        target=start_edge+10001;
        at_edge(target,CLEAR_IRQ);
        if (dut.u_core.period_evt!==1 || dut.u_core.clear_irq[0]!==1)
            $fatal(1,"missed W1C and period event collision");
        #1;
        if (cycles!=target || dut.u_core.pending_q[0]!==1)
            $fatal(1,"W1C lost a simultaneous event");
        wait_flag(2);
        if (irq!==1) $fatal(1,"period IRQ lost");
        command(CLEAR_IRQ,32'h8001,0);
        if (irq!==0) $fatal(1,"period IRQ did not clear");
        wr(FLAGS,255); wr(RATE,3750); wr(U,7500); wr(V,4001); wr(W,309);
        wr(COMMIT,1); wait(dut.u_core.cfg_pending_q===1);
        wr(ARG,0);
        target=start_edge+20000;
        at_edge(target,SW_FAULT);
        if (dut.u_core.u_pwm.frame_end!==1 || dut.u_core.sw_fault!==1 ||
            dut.u_core.cancel_cfg!==1) $fatal(1,"missed frame-end collision");
        #1;
        if (cycles!=target || dut.u_core.pwm_applied!==0 ||
            dut.u_core.fault_q[2]!==1 || {hi,lo}!==0)
            $fatal(1,"fault priority");
        wait_flag(3); check_reg(RESULT,4); check_reg(APPLIED,1);
        if (dut.u_core.u_pwm.rate_q!==5000) $fatal(1,"aborted rate took effect");
        finish_test();
        $display("PASS CMD offset_ps=%0d formats=64 STOP overrides invalid, IRQ set wins, SW_FAULT cancels CFG at F",offset);
        $finish;
    end
endmodule
`default_nettype wire
