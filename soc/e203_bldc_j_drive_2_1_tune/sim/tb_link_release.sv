`timescale 1ns/1ps
`default_nettype none
// Mirror the O13 reset wiring, with no programmer, PLL or CPU involved.
// Both clocks can stop. Coincident rising edges exercise release ordering.
module tb_link_release;
    reg b = 0, m = 0, pause_b = 0, pause_m = 0;
    always #25 if (!pause_b) b = ~b;
    always #5  if (!pause_m) m = ~m;
    reg fabric_n = 1, safe_n = 1;
    wire raw_safe_n = fabric_n && safe_n;
    wire bus_n;
    bldc_cdc_reset_sync u_bldc_bus_reset (
        .clk_i(b), .async_rst_ni(fabric_n), .rst_no(bus_n)
    );
    reg cmd = 0, rd = 0, ready = 0;
    wire accept, valid, err, irq;
    wire [31:0] data;
    wire [2:0] hi, lo;
    localparam [31:0] WORD = 32'hc0de_1325;
    bldc_icb #(.MIN_DEAD_TICKS(100), .SYNC_LINK_SAFETY(1)) dut (
        .clk_bus_i(b), .rst_bus_ni(bus_n), .clk_motor_i(m), .rst_motor_ni(1'b1),
        .safe_async_ni(raw_safe_n), .break_async_i(1'b0), .hall_async_i(3'b001),
        .icb_cmd_valid_i(cmd), .icb_cmd_ready_o(accept), .icb_cmd_read_i(rd),
        .icb_cmd_addr_i(32'h1004_002c), .icb_cmd_wdata_i(WORD), .icb_cmd_wmask_i(4'hf),
        .icb_rsp_valid_o(valid), .icb_rsp_ready_i(ready), .icb_rsp_err_o(err),
        .icb_rsp_rdata_o(data), .hi_on_o(hi), .lo_on_o(lo), .irq_o(irq),
        .adc_din_i(3'b000), .adc_nsel_o(), .adc_sck_o()
    );
    wire link_reset_n = dut.u_cdc.reset_all_n;
    wire meta = dut.u_cdc.u_motor_reset.release_meta_q;
    wire [3:0] motor = {meta, dut.rst_m_n, dut.u_core.rst_n, dut.link_up};
    always @(hi or lo) if ($time > 2 && {hi,lo} !== 0)
        $fatal(1, "unexpected drive during link test");

    task automatic check_cut;
        if ({link_reset_n, dut.rst_b_n, motor, hi, lo, irq} !== 0)
            $fatal(1, "link failed to reset asynchronously at %0t", $time);
    endtask
    // On the second bus edge the safety qualifier releases. Even if this
    // edge coincides with a motor edge the motor chain must still be clear.
    task automatic release_bus;
        begin
            @(posedge b); #0.001;
            check_cut();
            @(posedge b); #0.001;
            if ({bus_n, link_reset_n, motor} !== 6'b11_0000)
                $fatal(1, "wrong release at second bus edge");
        end
    endtask
    task automatic release_motor;
        begin
            @(posedge m); #0.001;
            if (motor !== 4'b1000) $fatal(1, "motor E1");
            @(posedge m); #0.001;
            if (motor !== 4'b1110) $fatal(1, "motor E2");
            repeat (6) @(posedge b);
            #0.001;
            if ({dut.rst_b_n, dut.link_up, dut.u_cdc.m_link_up_o} !== 3'b111 ||
                {hi, lo, dut.u_core.running, dut.u_core.configured_q} !== 0)
                $fatal(1, "link recovery or stale state");
        end
    endtask
    task automatic stalled;
        if ({bus_n, valid, accept, err} !== 4'b1100 || data !== WORD)
            $fatal(1, "safety-only reset lost a pending CPU response");
    endtask
    task automatic stall_read;
        begin
            // Write ARG, then read it while accepting the write response.
            @(negedge b); cmd = 1; rd = 0; ready = 1;
            @(posedge b); #0.001;
            if ({valid, err, accept} !== 3'b101) $fatal(1, "ARG write failed");
            @(negedge b); rd = 1;
            @(posedge b); #0.001;
            ready = 0; cmd = 0; #0.001;
            stalled();
        end
    endtask
    initial begin
        #1 fabric_n = 0;
        #1 check_cut();
        #10 fabric_n = 1;
        release_bus();
        release_motor();

        // A pulse entirely between edges with sys20 stopped. Motor clocks
        // alone cannot release the link. CPU reset must remain deasserted.
        stall_read();
        @(negedge b); pause_b = 1;
        #1 safe_n = 0;
        #1 check_cut(); stalled();
        safe_n = 1;
        #1;
        if (dut.u_core.safe_async_ni !== 1'b1) $fatal(1, "raw safety gate delayed");
        repeat (12) begin @(posedge m); #0.001; check_cut(); stalled(); end
        pause_b = 0;
        release_bus();
        stalled();
        release_motor();
        stalled();
        if (dut.u_regs.argument !== 0) $fatal(1, "stale link-owned ARG");
        ready = 1;
        @(posedge b); #0.001;
        if ({valid,accept} !== 2'b01) $fatal(1, "pending response did not drain");

        // A fabric reset cancels the pending response. Hold motor100 stopped
        // beyond the bus release to check that no handshake escapes early.
        stall_read();
        @(negedge m); pause_m = 1;
        #1 fabric_n = 0;
        #1 check_cut();
        if ({bus_n,valid,accept} !== 0) $fatal(1, "fabric reset did not cancel ICB");
        fabric_n = 1;
        release_bus();
        repeat (6) begin
            @(posedge b); #0.001;
            if ({motor,valid} !== 0) $fatal(1, "release with motor clock stopped");
        end
        pause_m = 0;
        release_motor();
        if ({valid,accept} !== 2'b01) $fatal(1, "ICB recovery");
        $display("PASS link_release: bus E1/E2, motor E1/E2, stopped clocks, async cut, stalled ICB retention/cancellation");
        $finish;
    end
    initial #20000 $fatal(1, "link release watchdog");
endmodule
`default_nettype wire
