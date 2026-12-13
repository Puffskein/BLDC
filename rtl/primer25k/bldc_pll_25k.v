`timescale 1ns/1ps
`default_nettype none
// Alternative board clock source for the standalone BLDC slice. One PLLA.
// Do not cascade this with the CPU-only clk_unit or feed it a gated clock.
module bldc_pll_25k (
    input  wire clk50_i, rst_ni,
    output wire clk_sys_o, clk_motor_o, clk_rtc_o,
    output wire rst_sys_no, rst_motor_no, lock_valid_o
);
    wire pll_locked;
    PLLA pll (
        .CLKIN(clk50_i), .CLKFB(1'b0), .RESET(~rst_ni), .PLLPWD(1'b0),
        .RESET_I(1'b0), .RESET_O(1'b0), .LOCK(pll_locked),
        .CLKOUT0(clk_sys_o), .CLKOUT1(clk_motor_o), .CLKOUT2(), .CLKOUT3(),
        .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUT(), .MDRDO(),
        .PSSEL(3'b0), .PSDIR(1'b0), .PSPULSE(1'b0), .SSCPOL(1'b0),
        .SSCON(1'b0), .SSCMDSEL(7'b0), .SSCMDSEL_FRAC(3'b0),
        .MDWDI(8'b0), .MDCLK(1'b0), .MDOPC(2'b0), .MDAINC(1'b0)
    );
    // 50 x 18 = 900 MHz VCO. CLKOUT0 /50 = 18 MHz, CLKOUT1 /9 = 100 MHz.
    defparam pll.FCLKIN = "50";
    defparam pll.IDIV_SEL = 1;
    defparam pll.FBDIV_SEL = 1;
    defparam pll.MDIV_SEL = 18;
    defparam pll.MDIV_FRAC_SEL = 0;
    defparam pll.CLKFB_SEL = "INTERNAL";
    defparam pll.ODIV0_SEL = 50;
    defparam pll.ODIV0_FRAC_SEL = 0;
    defparam pll.ODIV1_SEL = 9;
    defparam pll.CLKOUT0_EN = "TRUE";
    defparam pll.CLKOUT1_EN = "TRUE";
    defparam pll.CLKOUT2_EN = "FALSE";
    defparam pll.CLKOUT3_EN = "FALSE";
    defparam pll.CLKOUT4_EN = "FALSE";
    defparam pll.CLKOUT5_EN = "FALSE";
    defparam pll.CLKOUT6_EN = "FALSE";
    defparam pll.CLK0_IN_SEL = 1'b0;
    defparam pll.CLK0_OUT_SEL = 1'b0;
    defparam pll.CLK1_IN_SEL = 1'b0;
    defparam pll.CLK1_OUT_SEL = 1'b0;
    defparam pll.ICP_SEL = 6'bxxxxxx;
    defparam pll.LPF_RES = 3'bxxx;
    defparam pll.LPF_CAP = 2'b00;

    // Only synchronizer stages see asynchronous release of raw LOCK/reset.
    // Pulses on LOCK restart the entire 2 ms interval, even between edges.
    wire raw_ok_n = rst_ni && pll_locked;
    (* ASYNC_REG="TRUE", syn_preserve=1 *) reg [1:0] ref_pipe = 0;
    always @(posedge clk50_i or negedge raw_ok_n)
        if (!raw_ok_n) ref_pipe <= 2'b00;
        else ref_pipe <= {ref_pipe[0],1'b1};

    wire ref_ok_n = ref_pipe[1];
    reg [16:0] stable_count = 0;
    reg qualified = 0;
    always @(posedge clk50_i or negedge ref_ok_n) begin
        if (!ref_ok_n) begin
            stable_count <= 0;
            qualified <= 0;
        end else if (!qualified) begin
            if (stable_count == 17'd99999) qualified <= 1;
            else stable_count <= stable_count + 1'b1;
        end
    end
    // Qualification belongs to the 50 MHz reference domain. Each clock
    // releases its own reset. A falling LOCK needs no running output clock.
    assign lock_valid_o = qualified;
    (* ASYNC_REG="TRUE", syn_preserve=1 *) reg [2:0] sys_pipe = 0;
    (* ASYNC_REG="TRUE", syn_preserve=1 *) reg [2:0] motor_pipe = 0;
    always @(posedge clk_sys_o or negedge qualified)
        if (!qualified) sys_pipe <= 0;
        else sys_pipe <= {sys_pipe[1:0],1'b1};
    always @(posedge clk_motor_o or negedge qualified)
        if (!qualified) motor_pipe <= 0;
        else motor_pipe <= {motor_pipe[1:0],1'b1};
    assign rst_sys_no = sys_pipe[2];
    assign rst_motor_no = motor_pipe[2];

    // Preserve the original CPU-base RTC, independent of the motor divider.
    reg [8:0] rtc_div = 0 /* synthesis syn_preserve=1 */;
    always @(posedge clk_sys_o or negedge rst_sys_no)
        if (!rst_sys_no) rtc_div <= 0;
        else rtc_div <= rtc_div + 1'b1;
    assign clk_rtc_o = rtc_div[8];
endmodule
`default_nettype wire
