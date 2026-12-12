`timescale 1ns/1ps
// TEST FIXTURE ONLY: ideal clock/lock source for testing our reset/divider RTL.
// This is NOT Gowin's PLLA model and does not verify analog PLL operation.
// Never include this file in a synthesis project or claim vendor-model coverage.
module PLLA #(
    parameter FCLKIN="50", IDIV_SEL=1, FBDIV_SEL=1, MDIV_SEL=18,
    parameter MDIV_FRAC_SEL=0, CLKFB_SEL="INTERNAL", ODIV0_SEL=50,
    parameter ODIV0_FRAC_SEL=0, CLKOUT0_EN="TRUE",
    parameter CLKOUT1_EN="FALSE", CLKOUT2_EN="FALSE", CLKOUT3_EN="FALSE",
    parameter CLKOUT4_EN="FALSE", CLKOUT5_EN="FALSE", CLKOUT6_EN="FALSE",
    parameter CLK0_IN_SEL=0, CLK0_OUT_SEL=0,
    parameter ICP_SEL=6'bxxxxxx, LPF_RES=3'bxxx, LPF_CAP=2'b00
) (
    input CLKIN, CLKFB, RESET, PLLPWD, RESET_I, RESET_O,
    input [2:0] PSSEL, input PSDIR, PSPULSE, SSCPOL, SSCON,
    input [6:0] SSCMDSEL, input [2:0] SSCMDSEL_FRAC,
    input MDCLK, input [1:0] MDOPC, input MDAINC, input [7:0] MDWDI,
    output CLKOUT0, LOCK, CLKOUT1, CLKOUT2, CLKOUT3, CLKOUT4,
    output CLKOUT5, CLKOUT6, CLKFBOUT, output [7:0] MDRDO
);
    reg oscillator=0;
    reg inhibit_lock=0; // Driven by the test to emulate loss of lock.
    always #27.777778 oscillator = ~oscillator;
    assign CLKOUT0 = oscillator;
    assign LOCK = ~RESET & ~inhibit_lock;
    assign {CLKOUT1,CLKOUT2,CLKOUT3,CLKOUT4,CLKOUT5,CLKOUT6,CLKFBOUT,MDRDO} = 15'b0;
    initial begin
        if (FCLKIN != "50" || IDIV_SEL != 1 || FBDIV_SEL != 1 ||
            MDIV_SEL != 18 || ODIV0_SEL != 50 || CLKFB_SEL != "INTERNAL" ||
            MDIV_FRAC_SEL != 0 || ODIV0_FRAC_SEL != 0)
            $fatal(1,"PLLA configuration differs from reviewed 50 -> 18 MHz contract");
    end
endmodule
