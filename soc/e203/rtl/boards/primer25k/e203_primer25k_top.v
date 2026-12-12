// Tang Primer 25K CPU base: clock, reset and onboard UART only.
// Motor pins/100 MHz clock are added when the BLDC peripheral is integrated.
module e203_primer25k_top (
    input  clk50,
    input  reset_btn, // Dock S1/H11: HIGH when pressed
    input  uart_rx,
    output uart_tx
);
    wire [31:0] gpio_in = {15'h7fff, uart_rx, 16'hffff};
    wire [31:0] gpio_out;
    assign uart_tx = gpio_out[17];

    e203_soc_demo u_soc (
        .clk_in(clk50), .erstn(~reset_btn),
        .gpio_in(gpio_in), .gpio_out(gpio_out),
        .tck(1'b0), .tms(1'b1), .tdi(1'b1), .tdo(),
        .qspi_in(4'hf), .qspi_out(), .qspi_sck(), .qspi_cs(),
        .dbgmode0_n(1'b1), .dbgmode1_n(1'b1), .dbgmode3_n(1'b1),
        .bootrom_n(1'b0), .aon_pmu_dwakeup_n(1'b1),
        .aon_pmu_padrst(), .aon_pmu_vddpaden()
    );
endmodule
