// Tang Primer 25K + course driver. This profile has NO runtime output-enable bit.
// Keep the default high impedance. The enabled profile is for logic simulation.
`timescale 1ns/1ps
`default_nettype none
module e203_primer25k_pwm_top #(
    parameter integer MOTOR_OUTPUT_ENABLE = 0
) (
    input  wire       clk50, reset_btn, break_btn,
    input  wire       uart_rx,
    output wire       uart_tx,
    input  wire [2:0] hall_pad_i,           // {C,B,A}
    inout  wire [2:0] hin_pad, lin_pad,     // {W,V,U}, J7.10..12 and J7.7..9
    input  wire [2:0] adc_din_i,
    output wire       adc_nsel_o, adc_sck_o
);
    assign adc_nsel_o = 1'b1;
    assign adc_sck_o  = 1'b0;
    wire [31:0] gpio_out;
    // Physical readback is diagnostic only. It never controls a gate.
    // Keep the six actual Core requests observable even when the pad OEs
    // are tied low. External pad samples are separate GPIO[22:17].
    wire [2:0] hi_on, lo_on;
    wire [31:0] gpio_in = {9'h0ff, hin_pad, lin_pad, uart_rx, 2'b11, hi_on, lo_on,
                           1'b1, adc_din_i, 4'hf};
    assign uart_tx = gpio_out[17];

    wire [2:0] hin_data, lin_data, hall_async;
    wire pad_oe;
    // S2 goes directly to Core in BOTH profiles. The legacy adapter's
    // break_async_o includes !MOTOR, so using it here would mask S2 while
    // disabled and prevent verifying isolation with a running Core.
    e203_soc_demo u_soc (
        .hall_async_i(hall_async), .break_async_i(break_btn),
        .hi_on_o(hi_on), .lo_on_o(lo_on),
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
    // Both inputs active high is the provisional simulation convention.
    bldc_board_io #(
        .DIAGNOSTIC(0), .H_ACTIVE(1), .L_ACTIVE(1),
        .MOTOR_OUTPUT_ENABLE(MOTOR_OUTPUT_ENABLE)
    ) u_pads (
        .s2_i(break_btn | reset_btn), .diag_gpio_i(4'b0),
        .hall_pad_i(hall_pad_i), .hall_async_o(hall_async), .break_async_o(),
        .hi_on_i(hi_on), .lo_on_i(lo_on),
        .pad_oe_o(pad_oe), .hin_o(hin_data), .lin_o(lin_data)
    );

    // Tri-state only at the top-level pins. In the enabled build a fault
    // drives the OFF code, never a floating bridge input.
    generate
        if (MOTOR_OUTPUT_ENABLE == 1) begin : g_drive
            assign hin_pad = pad_oe ? hin_data : 3'bzzz;
            assign lin_pad = pad_oe ? lin_data : 3'bzzz;
        end else begin : g_isolate
            assign hin_pad = 3'bzzz;
            assign lin_pad = 3'bzzz;
        end
    endgenerate
endmodule
`default_nettype wire
