`timescale 1ns/1ps
`default_nettype none
// Registered CFG/CMD frame-boundary regression.
// Use the original BFM. Pause the motor clock at a falling edge so the
// synchronizer sees the first request edge at a chosen tick. No DUT force.
module tb_rx_frame;
    `include "master.svh"
    integer lead, start_edge, target_edge, first_edge, apply_edge;
    integer loads=0, takes=0, applies=0, dones=0;
    integer capture_tick, take_tick;
    bit monitor=0;
    always @(posedge dut.u_core.running) start_edge=cycles;
    always @(posedge m) if(monitor) begin
        if (dut.u_cdc.u_cfg.offered && !dut.u_cdc.u_cfg.g_rx.valid_q) begin
            loads=loads+1;
            #0.001;
            capture_tick=cycles;
            if (dut.m_cfg_data !== frozen_cfg || !dut.m_cfg_valid)
                $fatal(1,"uncaptured word");
        end else if (dut.m_cfg_valid && dut.m_cfg_ready) begin
            takes=takes+1;
            #0.001;
            take_tick=cycles;
        end
    end
    always @(posedge dut.u_core.pwm_applied) if(monitor) begin
        applies=applies+1;
        apply_edge=cycles;
    end
    always @(posedge dut.s_cfg_done) if(monitor) dones=dones+1;

    initial begin
        if (!$value$plusargs("LEAD=%d",lead)) lead=2;
        if(lead<0 || lead>2) $fatal(1,"LEAD must be 0, 1 or 2");
        boot();
        command(CLEAR_FAULT,1,0);
        defaults(); commit_cfg(0);
        start_uv();
        wr(FLAGS,255); wr(RATE,3750); wr(U,7500); wr(V,4001); wr(W,309);
        target_edge=start_edge+10000;
        // Two control sync stages, then one registered capture edge.
        while(cycles<target_edge-lead-3) @(negedge m);
        if (m!==0 || cycles!=target_edge-lead-3) $fatal(1,"stimulus alignment");
        monitor=1;
        men=0;
        wr(COMMIT,1);
        wait(dut.u_cdc.u_cfg.req_q===1);
        #1; men=1;
        @(posedge dut.u_core.period_evt); #1;
        first_edge=cycles;
        if(first_edge!=target_edge) $fatal(1,"first frame length");
        if (lead<2) begin
            if (dut.u_core.u_pwm.rate_q!==5000 || applies!=0 || dones!=0)
                $fatal(1,"late update leaked into current frame");
            @(posedge dut.u_core.period_evt); #1;
            if(cycles!=target_edge+10000) $fatal(1,"second frame length");
        end
        if (dut.u_core.u_pwm.rate_q!==3750 ||
            dut.u_core.u_pwm.compare.ccr_u_q!==7500 ||
            dut.u_core.u_pwm.compare.ccr_v_q!==4001 ||
            dut.u_core.u_pwm.compare.ccr_w_q!==309) $fatal(1,"torn config");
        wait_flag(1); check_reg(APPLIED,2); check_reg(SEQ,32'h00020002);
        finish_test();
        if(loads!=1 || takes!=1 || applies!=1 || dones!=1 ||
           capture_tick!==target_edge-lead || take_tick!==capture_tick+1 ||
           apply_edge!==target_edge+(lead==2?0:10000))
            $fatal(1,"wrong load/take/apply/done count or edge");
        $display("PASS RX frame offset_ps=%0d capture=F_delta_%0d take=F_delta_%0d apply=F_delta_%0d once",
                 offset,capture_tick-target_edge,take_tick-target_edge,apply_edge-target_edge);
        $finish;
    end
endmodule
`default_nettype wire
