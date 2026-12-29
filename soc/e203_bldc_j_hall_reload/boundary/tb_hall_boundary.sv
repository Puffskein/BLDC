`timescale 1ns/1ps
`default_nettype none
// Separate regression for Timing3 or a pipeline experiment. Only BFM inputs
// change. Internal nets are observed, never forced. No physical timing model.
module tb_hall_boundary;
    `include "master.svh"
    integer delta, start_edge, F;
    always @(posedge dut.u_core.running) start_edge=cycles;
    wire reset_n = dut.rst_m_n;
    wire [1:0] v_drive = dut.u_core.u_pwm.g_bridge[1].dt.drive_q;
    wire [1:0] v_req = dut.u_core.u_pwm.g_bridge[1].dt.request;
    wire v_kill = dut.u_core.u_pwm.g_bridge[1].dt.kill_i;
    wire [5:0] gates = {hi,lo};
    wire [2:0] synced = dut.u_core.u_hall.hall_sync_q;
    wire changed = dut.u_core.hall_update;
    wire hall_fault = dut.u_core.hall_fault;
    wire cancel = dut.u_core.cancel_cfg;
    wire frame_end = dut.u_core.u_pwm.frame_end;
    wire applied = dut.u_core.pwm_applied;
    wire [12:0] active_k = dut.u_core.u_pwm.rate_q;
    wire latched = dut.u_core.fault_q[1];
    wire meta = dut.u_cdc.u_motor_reset.release_meta_q;
    reg mark_F=0;
    initial begin
        if (!$value$plusargs("DELTA=%d",delta)) delta=0;
        // Use the exact bit from the STA report: 010 -> 000 toggles Hall[1].
        // The BFM selects UV to exercise the V sink. This is a logical
        // stimulus for a diagnostic core, not a motor commutation table.
        hall=3'b010;
        boot(); command(CLEAR_FAULT,1,0);
        defaults(); commit_cfg(0); snapshot();
        if(state[20:16]!==5'b11010) $fatal(1,"expected valid Hall=2");
        command(SET_PHASE,{7'b0,state[15:0],state[18:16],6'b00_11_01},0);
        command(START,0,0);
        if (v_drive!==2'b01 || gates!==6'b001010) $fatal(1,"V phase sink missing");
        if ($test$plusargs("RESET_CASE")) begin
            @(negedge m); men=0;
            if ($test$plusargs("trace")) begin
                $dumpfile("reset_v.vcd");
                $dumpvars(0,m,men,mrst,meta,reset_n,v_drive,v_req,v_kill,gates);
            end
            #13; mrst=0; #0.001;
            if ({reset_n,v_drive,gates}!==0) $fatal(1,"asynchronous cutoff failed");
            #19.999; mrst=1;
            repeat (3) @(negedge b);
            if ({reset_n,meta,gates}!==0) $fatal(1,"release with clock stopped");
            men=1;
            @(posedge m); #0.001;
            if ({meta,reset_n}!==2'b10) $fatal(1,"first release edge");
            @(posedge m); #0.001;
            if ({meta,reset_n}!==2'b11) $fatal(1,"second release edge");
            repeat(20) begin
                @(posedge m); #0.001;
                if ({gates,v_drive,v_req}!==0 || v_kill!==1) $fatal(1,"spontaneous drive");
            end
            finish_test();
            $display("PASS V reset offset_ps=%0d stopped cutoff, two-edge release, no restart",offset);
        end else begin
            if (delta < -1 || delta > 1) $fatal(1,"bad delta");
            F=start_edge+10000;
            wr(FLAGS,255); wr(RATE,3750); wr(U,7500); wr(V,4001); wr(W,309);
            wr(COMMIT,1); wait(dut.u_core.cfg_pending_q===1);
            // HALL_CFG filter=4. Two synchronizers + 4 stable samples.
            // Keep the stimulus identical to catch an extra pipeline cycle.
            while(cycles<F+delta-6) @(negedge m);
            if(m!==0 || cycles!=F+delta-6) $fatal(1,"alignment");
            if ($test$plusargs("trace")) begin
                $dumpfile("hall_frame.vcd");
                $dumpvars(0,m,hall,synced,changed,hall_fault,cancel,frame_end,applied,
                          active_k,v_drive,v_kill,gates,latched,mark_F);
            end
            #1; hall=3'b000;
            repeat (5) begin
                @(posedge m);
                if (changed!==0 || hall_fault!==0) $fatal(1,"early Hall decision");
                #0.001;
                if (cycles==F) mark_F=1;
            end
            @(posedge m);
            if (changed!==1 || hall_fault!==1)
                $fatal(1,"Hall decision shifted, expected F delta=%0d; check pipeline latency",delta);
            if (delta==0 && (frame_end!==1 || cancel!==1))
                $fatal(1,"fault did not cancel pending update at frame end");
            #0.001;
            if(cycles==F) mark_F=1;
            if (cycles!=F+delta || latched!==1 || {gates,v_drive}!==0)
                $fatal(1,"delayed V blanking or fault latch");
            wait_flag(1); read_reg(RESULT);
            if(delta<=0) begin
                if(r[3:0]!==4 || active_k!==5000) $fatal(1,"fault leaked update");
                check_reg(APPLIED,1);
            end else begin
                if(r[3:0]!==0 || active_k!==3750) $fatal(1,"previous update lost");
                check_reg(APPLIED,2);
            end
            finish_test();
            $display("PASS Hall offset_ps=%0d F_delta=%0d K=%0d APPLIED=%0d V off",offset,delta,active_k,r);
        end
        $finish;
    end
endmodule
`default_nettype wire
