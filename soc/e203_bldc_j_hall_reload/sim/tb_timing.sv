`timescale 1ns/1ps
`default_nettype none
// ICB bus-functional driver. All nets dumped here are aliases or test inputs.
// The independent CPU/PLIC test is in tb_soc_bldc.sv.
module tb_timing;
    `include "master.svh"
    wire cfg_req = dut.u_cdc.u_cfg.req_q;
    wire cfg_meta = dut.u_cdc.u_cfg.u_req_sync.meta_q;
    wire cfg_sync = dut.u_cdc.u_cfg.req_sync;
    wire cfg_valid = dut.m_cfg_valid;
    wire cfg_take = dut.u_core.cfg_take;
    wire cfg_ack = dut.u_cdc.u_cfg.ack_q;
    wire cfg_done = dut.s_cfg_done;
    wire cfg_busy = dut.u_regs.cfg_busy;
    wire [12:0] bus_k = dut.s_cfg_data[12:0];
    wire [12:0] local_k = dut.m_cfg_data[12:0];
    wire [12:0] active_k = dut.u_core.u_pwm.rate_q;
    wire [16:0] local_u = dut.m_cfg_data[29:13];
    wire applied = dut.u_core.pwm_applied;
    wire running = dut.u_core.running;
    wire [5:0] gates = {hi,lo};
    wire fast_arm = dut.u_core.u_pwm.fast_armed_q;
    wire [1:0] capture = dut.u_core.u_pwm.break_capture_q;
    wire break_meta = dut.u_core.u_pwm.break_meta_q;
    wire break_sync = dut.u_core.break_sync;
    wire fault = dut.u_core.fault_q[0];
    wire pending = dut.u_core.pending_q[2];
    wire irq_motor = dut.irq_motor;
    wire snap_take = dut.u_core.snap_take;
    wire snap_done = dut.s_snap_done;
    wire snap_pending = dut.s_snap_data[34];
    wire rst_bus_n = dut.rst_b_n;
    wire rst_motor_n = dut.rst_m_n;
    wire rst_core_n = dut.u_core.rst_n;
    wire release_meta = dut.u_cdc.u_motor_reset.release_meta_q;
    wire link_up = dut.link_up;
    wire clear_irq = dut.u_core.clear_irq[2];
    wire clear_fault = dut.u_core.clear_fault[0];
    reg locked = 0;
    always @(gates or locked)
        if (locked && gates!==0) $fatal(1,"unexpected gate activity");
    initial if ($test$plusargs("dump")) begin
        $dumpfile("timing.vcd");
        $dumpvars(0,b,m,men,brake,mrst,rst_bus_n,rst_motor_n,rst_core_n,
            release_meta,link_up,cfg_req,cfg_meta,cfg_sync,cfg_valid,cfg_take,
            cfg_ack,cfg_done,cfg_busy,bus_k,local_k,active_k,local_u,applied,
            running,gates,fast_arm,capture,break_meta,break_sync,fault,pending,
            irq_motor,irq,snap_take,snap_done,snap_pending,clear_irq,clear_fault);
    end

    // One load and exactly one core take for each request, one edge apart.
    integer loads=0, takes=0, last_load=-1;
    reg [102:0] held;
    always @(posedge m) if (rst_motor_n) begin
        if (dut.u_cdc.u_cfg.offered && !cfg_valid) begin
            loads=loads+1;
            held=dut.s_cfg_data;
            #0.001;
            last_load=cycles;
            if (!cfg_valid || dut.m_cfg_data!==held) $fatal(1,"RX capture");
            $display("RX load K=%0d t=%t",local_k,$time);
        end else if (cfg_take) begin
            takes=takes+1;
            if (dut.m_cfg_data!==held) $fatal(1,"payload changed");
            #0.001;
            if (cycles!=last_load+1) $fatal(1,"expected one RX pipeline stage");
            $display("RX taken K=%0d t=%t",local_k,$time);
        end
    end
    initial begin
        boot(); command(CLEAR_FAULT,1,0);
        defaults(); wr(RATE,3750); wr(U,7500);
        commit_cfg(0);
        check_reg(APPLIED,1);
        if (active_k!==3750 || local_u!==7500 || loads!=1 || takes!=1)
            $fatal(1,"CFG application");
        command(IRQ_MASK,4,0); start_uv(); command(CLEAR_IRQ,127,0);
        @(negedge m); men=0;
        #12; brake=1;
        #0.001; locked=1;
        if (gates!==0 || fast_arm!==0 || running!==1 || break_sync!==0 || fault!==0)
            $fatal(1,"asynchronous control leakage or late inhibit");
        #2.999; brake=0; #25;
        if (capture!==3 || irq!==0 || pending!==0 || running!==1)
            $fatal(1,"stopped clock lost Break");
        men=1;
        @(posedge m); #0.001;
        if ({break_meta,break_sync,fault,pending}!==4'b1000) $fatal(1,"Break E1");
        @(posedge m); #0.001;
        if ({break_sync,running,fault,pending}!==4'b1000) $fatal(1,"Break E2");
        @(posedge m); #0.001;
        if ({fault,pending}!==2'b10) $fatal(1,"Break E3");
        @(posedge m); #0.001;
        if ({pending,irq_motor}!==2'b11) $fatal(1,"Break E4");
        repeat(3) @(posedge b); #0.001;
        if (irq!==1) $fatal(1,"no IRQ");
        snapshot();
        if (!state[24] || !causes[2]) $fatal(1,"missing snapshot");
        command(CLEAR_IRQ,4,0);
        if (irq!==0 || fault!==1 || snap_pending!==1) $fatal(1,"clear/hold");
        command(CLEAR_FAULT,1,0);
        if (fault!==0 || running!==0 || fast_arm!==1) $fatal(1,"bad re-arm");
        locked=0;
        start_uv();
        // Asynchronous motor-only reset with stopped motor clock.
        @(negedge m); men=0; #13; mrst=0; #0.001; locked=1;
        if ({gates,rst_bus_n,rst_motor_n,rst_core_n,link_up}!==0)
            $fatal(1,"late reset assertion");
        #19.999; mrst=1;
        repeat(3) @(negedge b);
        if (rst_bus_n!==1 || {rst_motor_n,rst_core_n,link_up}!==0)
            $fatal(1,"release without motor clock");
        men=1;
        @(posedge m); #0.001;
        if ({release_meta,rst_motor_n,rst_core_n,link_up}!==4'b1000)
            $fatal(1,"bad first release edge");
        @(posedge m); #0.001;
        if ({release_meta,rst_motor_n,rst_core_n,link_up}!==4'b1110)
            $fatal(1,"motor and core must release together");
        repeat(4) @(negedge b);
        check_reg(STATUS,1); check_reg(SEQ,0);
        finish_test();
        $display("PASS timing offset_ps=%0d RX, Break E1-E4, SNAP, IRQ, reset release",offset);
        $finish;
    end
endmodule
`default_nettype wire
