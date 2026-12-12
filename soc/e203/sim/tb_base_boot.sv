`timescale 1ns/1ps
`define MAIN dut.u_soc.e203_soc_ins.u_e203_subsys_top.u_e203_subsys_main
`define PERIPS `MAIN.u_e203_subsys_perips
`define CSR `MAIN.u_e203_cpu_top.u_e203_cpu.u_e203_core.u_e203_exu.u_e203_exu_csr
`define AON dut.u_soc.e203_soc_ins.u_e203_subsys_top.u_sirv_aon_top.u_sirv_aon_wrapper
module tb_base_boot;
    reg clk50 = 0, reset_btn = 1;
    wire uart_tx;
    always #10 clk50 = ~clk50;
    e203_primer25k_top dut(.clk50(clk50), .reset_btn(reset_btn),
                          .uart_rx(1'b1), .uart_tx(uart_tx));
    initial begin #2000; reset_btn = 0; end
    integer timer_traps = 0, sleep_cycles = 0;
    integer rtc_reset_edges = 0;
    always @(posedge dut.u_soc.lfextclk)
        if (dut.u_soc.reset_n === 1'b0) rtc_reset_edges = rtc_reset_edges + 1;
    always @(posedge dut.u_soc.reset_n) begin
        if (rtc_reset_edges < 4) $fatal(1, "AON reset released before four RTC edges");
        if (`AON.io_rtc !== 1'b0) $fatal(1, "RTC toggle not initialized by reset");
    end
    wire core_clk = `PERIPS.clk;
    always @(posedge core_clk) if (`PERIPS.rst_n === 1'b1) begin
        if ((`MAIN.clint_tmr_irq !== 1'b0 && `MAIN.clint_tmr_irq !== 1'b1) ||
            (`MAIN.aon_rtcToggle_a !== 1'b0 && `MAIN.aon_rtcToggle_a !== 1'b1))
            $fatal(1, "unknown RTC/CLINT signal after reset");
        if (`MAIN.core_wfi === 1'b1) sleep_cycles = sleep_cycles + 1;
        if (`CSR.cmt_cause_ena) begin
            if (`CSR.cmt_cause !== 32'h80000007)
                $fatal(1, "unexpected trap %h", `CSR.cmt_cause);
            timer_traps = timer_traps + 1;
        end
        if (`PERIPS.expl_axi_icb_cmd_valid && `PERIPS.expl_axi_icb_cmd_ready)
            $fatal(1, "base firmware accessed reserved O13 window");
    end

    // Decode the physical UART TX pin, 8N1. Divisor is floor(18M/115200)-1.
    localparam realtime BIT_NS = 156.0 * 1000000000.0 / 18000000.0;
    // Explicit octal CR/LF also works with older Icarus string parsers.
    string expected = "BLDC_BASE_READY\015\012BASE_TIMER_WFI_OK\015\012";
    integer index = 0, bit_index;
    reg [7:0] byte_value;
    initial begin
        wait (reset_btn == 0);
        while (index < expected.len()) begin
            @(negedge uart_tx);
            #(BIT_NS / 2.0);
            if (uart_tx !== 0) $fatal(1, "bad UART start bit");
            for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1) begin
                #(BIT_NS); byte_value[bit_index] = uart_tx;
            end
            #(BIT_NS);
            if (uart_tx !== 1 || byte_value !== expected[index])
                $fatal(1, "UART byte %0d got=%h expected=%h", index, byte_value, expected[index]);
            index = index + 1;
        end
        // Observe idle for > two previous timer intervals: no stray re-trigger.
        repeat (40000) @(posedge core_clk);
        if (timer_traps != 2 || sleep_cycles < 100 || `MAIN.core_wfi !== 1'b1)
            $fatal(1, "timer/WFI mismatch traps=%0d sleep=%0d", timer_traps, sleep_cycles);
        if (`CSR.csr_mtvec_r < 32'h80000000 || `CSR.csr_mtvec_r >= 32'h80004000 ||
            `CSR.csr_mtvec_r[1:0] !== 2'b00)
            $fatal(1, "invalid mtvec");
        $display("PASS: CPU base boot UART_bytes=%0d timer_traps=%0d sleep_cycles=%0d", index, timer_traps, sleep_cycles);
        $finish;
    end
    initial begin
        #20000000;
        $fatal(1, "CPU base boot timeout (20 ms): UART=%0d traps=%0d sleep=%0d mie=%h mtvec=%h irq=%b",
               index, timer_traps, sleep_cycles, `CSR.csr_mie, `CSR.csr_mtvec_r, `MAIN.clint_tmr_irq);
    end
endmodule
