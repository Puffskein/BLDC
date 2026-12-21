`timescale 1ns/1ps
// Simulation fixture only. Do not compile alongside Gowin prim_sim.v.
// Count qualification with the real reference. The two ideal oscillators
// deliberately allow clock stops and LOCK glitches under testbench control.
module PLLA #(
    parameter FCLKIN="50", IDIV_SEL=1, FBDIV_SEL=1, MDIV_SEL=18,
    parameter MDIV_FRAC_SEL=0, CLKFB_SEL="INTERNAL", ODIV0_SEL=50,
    parameter ODIV0_FRAC_SEL=0, ODIV1_SEL=8, CLKOUT0_EN="TRUE",
    parameter CLKOUT1_EN="FALSE", CLKOUT2_EN="FALSE", CLKOUT3_EN="FALSE",
    parameter CLKOUT4_EN="FALSE", CLKOUT5_EN="FALSE", CLKOUT6_EN="FALSE",
    parameter CLK0_IN_SEL=0, CLK0_OUT_SEL=0, CLK1_IN_SEL=0, CLK1_OUT_SEL=0,
    parameter ICP_SEL=6'bxxxxxx, LPF_RES=3'bxxx, LPF_CAP=2'b00
) (
    input CLKIN, CLKFB, RESET, PLLPWD, RESET_I, RESET_O,
    input [2:0] PSSEL, input PSDIR, PSPULSE, SSCPOL, SSCON,
    input [6:0] SSCMDSEL, input [2:0] SSCMDSEL_FRAC,
    input MDCLK, input [1:0] MDOPC, input MDAINC, input [7:0] MDWDI,
    output CLKOUT0, LOCK, CLKOUT1, CLKOUT2, CLKOUT3, CLKOUT4,
    output CLKOUT5, CLKOUT6, CLKFBOUT, output [7:0] MDRDO
);
    reg inhibit_lock=0, pause_motor=0, pause_sys=0;
    reg sys=0, motor=0;
    always #(10.0*IDIV_SEL*ODIV0_SEL/(MDIV_SEL*FBDIV_SEL)) if (!pause_sys) sys=~sys;
    always #(10.0*IDIV_SEL*ODIV1_SEL/(MDIV_SEL*FBDIV_SEL)) if (!pause_motor) motor=~motor;
    assign CLKOUT0 = sys;
    assign CLKOUT1 = motor;
    assign LOCK = !(RESET || PLLPWD || inhibit_lock);
    assign {CLKOUT2,CLKOUT3,CLKOUT4,CLKOUT5,CLKOUT6,CLKFBOUT,MDRDO} = 14'b0;
    initial begin
        if (FCLKIN!="50" || IDIV_SEL!=1 || FBDIV_SEL!=1 || MDIV_SEL!=18 ||
            ODIV0_SEL!=50 || ODIV1_SEL!=9 || CLKFB_SEL!="INTERNAL" ||
            MDIV_FRAC_SEL!=0 || ODIV0_FRAC_SEL!=0 || CLKOUT0_EN!="TRUE" ||
            CLKOUT1_EN!="TRUE" || CLK0_IN_SEL || CLK0_OUT_SEL || CLK1_IN_SEL || CLK1_OUT_SEL)
            $fatal(1,"expected 50 -> 18/100 MHz, VCO = 900 MHz");
    end
endmodule
