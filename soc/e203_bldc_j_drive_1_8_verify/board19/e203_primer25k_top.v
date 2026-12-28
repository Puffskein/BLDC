// J-DRIVE-1.8-VERIFY / board19. Active-high J7 gates. Drive capable.
`timescale 1ns/1ps
`default_nettype none
module e203_primer25k_top (
    input  wire       clk50, reset_btn, break_btn,
    input  wire       uart_rx,
    output wire       uart_tx,
    input  wire [2:0] hall_pad_i,           // {C,B,A}
    output wire [2:0] hin_pad, lin_pad,     // {W,V,U}, J7.10..12 and J7.7..9
    input  wire [2:0] adc_din_i,
    output wire       adc_nsel_o, adc_sck_o
);
    localparam integer MOTOR_OUTPUT_ENABLE = 1;
    wire [31:0] gpio_out;
    // Internal diagnostic taps. GPIO[22:17] is no longer a pad readback.
    wire [2:0] hi_on, lo_on;
    wire [31:0] gpio_in = {9'h0ff, 6'b0, uart_rx, 2'b11, hi_on, lo_on,
                           1'b1, 3'b000, 4'hf};
    assign uart_tx = gpio_out[17];

    wire [2:0] hin_data, lin_data, hall_async;
    wire drive_permit;
    wire pad_oe;
    wire adapter_oe;
    // S2 has a direct path to the core's asynchronous, latched shutdown.
    e203_soc_demo u_soc (
        .adc_din_i(adc_din_i), .adc_nsel_o(adc_nsel_o), .adc_sck_o(adc_sck_o),
        .hall_async_i(hall_async), .break_async_i(break_btn),
        .hi_on_o(hi_on), .lo_on_o(lo_on),
        .drive_permit_o(drive_permit),
        .clk_in(clk50), .erstn(~reset_btn),
        .gpio_in(gpio_in), .gpio_out(gpio_out),
        .tck(1'b0), .tms(1'b1), .tdi(1'b1), .tdo(),
        .qspi_in(4'hf), .qspi_out(), .qspi_sck(), .qspi_cs(),
        .dbgmode0_n(1'b1), .dbgmode1_n(1'b1), .dbgmode3_n(1'b1),
        .bootrom_n(1'b0), .aon_pmu_dwakeup_n(1'b1),
        .aon_pmu_padrst(), .aon_pmu_vddpaden()
    );

    // Core gates both requests asynchronously with safe_async_ni (PLL lock
    // and reset) and trip. Also mask raw reset and S2 right at the adapter.
    // Both J7 input groups are configured as active high. No external enable on J7.
    bldc_board_io #(
        .DIAGNOSTIC(0), .H_ACTIVE(1), .L_ACTIVE(1),
        .MOTOR_OUTPUT_ENABLE(MOTOR_OUTPUT_ENABLE)
    ) u_pads (
        .s2_i(break_btn | reset_btn), .diag_gpio_i(4'b0),
        .hall_pad_i(hall_pad_i), .hall_async_o(hall_async), .break_async_o(),
        .hi_on_i(hi_on), .lo_on_i(lo_on),
        .pad_oe_o(adapter_oe), .hin_o(hin_data), .lin_o(lin_data)
    );

    // Force all six pins low except during an accepted guarded drive.
    // pad_oe is a logical permit, not a tristate output-enable. The GPIO
    // monitor sees internal PWM in DRYRUN, while the pins remain low.
    assign pad_oe = drive_permit && adapter_oe && !break_btn && !reset_btn;
    assign hin_pad = pad_oe ? hin_data : 3'b000;
    assign lin_pad = pad_oe ? lin_data : 3'b000;
endmodule
`default_nettype wire
