// Primer 25K diagnostic top. H10 (S2) is an independent hardware Break.
// No motor pads are declared, including when this file is built in the GUI.
module e203_primer25k_top (
    input wire clk50, input wire reset_btn, input wire break_btn,
    input wire uart_rx, output wire uart_tx
);
    wire [31:0] gpio_out;
    wire [2:0] hall_async_i;
    wire break_async_i;
    wire [2:0] hi_req, lo_req;
    bldc_board_io #(
        .DIAGNOSTIC(1),
        .MOTOR_OUTPUT_ENABLE(0)
    ) u_board_io (
        .s2_i(break_btn), .diag_gpio_i(gpio_out[3:0]), .hall_pad_i(3'b000),
        .hall_async_o(hall_async_i), .break_async_o(break_async_i),
        .hi_on_i(hi_req), .lo_on_i(lo_req),
        .pad_oe_o(), .hin_o(), .lin_o()
    );

    // GPIO inputs 8..13 are individual observations, never commutation feedback.
    // The GPIO input synchronizer can sample different PWM edges on each bit.
    wire [31:0] gpio_in = {15'h7fff,uart_rx,2'b11,hi_req,lo_req,8'hff};
    assign uart_tx = gpio_out[17];

    e203_soc_demo u_soc (
        .hall_async_i(hall_async_i),
        .break_async_i(break_async_i),
        .hi_on_o(hi_req),
        .lo_on_o(lo_req),
        .clk_in(clk50), .erstn(~reset_btn),
        .gpio_in(gpio_in), .gpio_out(gpio_out),
        .tck(1'b0), .tms(1'b1), .tdi(1'b1), .tdo(),
        .qspi_in(4'hf), .qspi_out(), .qspi_sck(), .qspi_cs(),
        .dbgmode0_n(1'b1), .dbgmode1_n(1'b1), .dbgmode3_n(1'b1),
        .bootrom_n(1'b0), .aon_pmu_dwakeup_n(1'b1),
        .aon_pmu_padrst(), .aon_pmu_vddpaden()
    );
endmodule
