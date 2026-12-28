`timescale 1ns/1ps
`default_nettype none
// No synchronizers, PWM generation or dead-time counters at the pad boundary.
// The motor core owns those, including latched trip and PLL/reset shutdown.
// DIAGNOSTIC selects the *source* at elaboration. Firmware cannot change it.
module bldc_board_io #(
    parameter integer DIAGNOSTIC = 1,
    // Generic defaults. Board19 J-DRIVE explicitly selects H_ACTIVE=1, L_ACTIVE=1.
    parameter integer H_ACTIVE = 1,
    parameter integer L_ACTIVE = 1,
    // Static opt-in only for a separately verified motor top. The S2 top keeps OE off.
    parameter integer MOTOR_OUTPUT_ENABLE = 0
) (
    input  wire       s2_i,            // Dock S2, active high
    input  wire [3:0] diag_gpio_i,     // bit 3 = test trip, bits 2:0 = test Hall
    input  wire [2:0] hall_pad_i,      // {C,B,A} in a future motor top
    output wire [2:0] hall_async_o,
    output wire       break_async_o,
    input  wire [2:0] hi_on_i, lo_on_i, // {W,V,U}, after all core interlocks
    output wire       pad_oe_o,
    output wire [2:0] hin_o, lin_o
);
    localparam POLARITY_VALID = (H_ACTIVE == 0 || H_ACTIVE == 1) &&
                                (L_ACTIVE == 0 || L_ACTIVE == 1);
    localparam MOTOR = (DIAGNOSTIC == 0) && (MOTOR_OUTPUT_ENABLE == 1)
                     && POLARITY_VALID;
    // A direct path to the asynchronous trip input, including during WFI.
    // No firmware bit can mask S2. An invalid profile holds the core in trip.
    assign break_async_o = s2_i | ((DIAGNOSTIC == 1) ? diag_gpio_i[3] : !MOTOR);
    assign hall_async_o  = (DIAGNOSTIC == 1) ? diag_gpio_i[2:0] : hall_pad_i;

    // OE is static. An enabled profile drives its OFF levels during Break.
    // When OE=0 these data bits are meaningless. The S2 diagnostic top has
    // no motor ports. Verify the OFF code on the actual board before use.
    assign pad_oe_o = MOTOR;
    wire inhibit = break_async_o | (|(hi_on_i & lo_on_i));
    wire [2:0] hi = inhibit ? 3'b000 : hi_on_i;
    wire [2:0] lo = inhibit ? 3'b000 : lo_on_i;
    assign hin_o = MOTOR ? (hi ^ {3{H_ACTIVE == 0}}) : 3'b000;
    assign lin_o = MOTOR ? (lo ^ {3{L_ACTIVE == 0}}) : 3'b000;
endmodule
`default_nettype wire
