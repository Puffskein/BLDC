// Board-specific replacement for rtl/core/e203_clk_unit.v.
// Include exactly ONE clk_unit in a project.
// PLLA ports/parameters: Gowin UG306, section 5.2; Sipeed 25K examples.
module clk_unit (
    output clkout_rtc,
    input  reset,             // Active LOW, matching e203_soc_demo
    input  clkin,             // 50 MHz oscillator
    output clkout_system,     // 18 MHz CPU / ICB clock
    output clkout_motor,    // 100 MHz motor clock
    output lock               // Qualified lock, synchronously released
);
    wire pll_locked;
    PLLA pll (
        .CLKIN(clkin), .CLKFB(1'b0), .RESET(~reset),
        .PLLPWD(1'b0), .RESET_I(1'b0), .RESET_O(1'b0),
        .CLKOUT0(clkout_system), .LOCK(pll_locked),
        .CLKOUT1(clkout_motor), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(),
        .CLKOUT5(), .CLKOUT6(), .CLKFBOUT(), .MDRDO(),
        .PSSEL(3'b0), .PSDIR(1'b0), .PSPULSE(1'b0),
        .SSCPOL(1'b0), .SSCON(1'b0), .SSCMDSEL(7'b0),
        .SSCMDSEL_FRAC(3'b0), .MDCLK(1'b0), .MDOPC(2'b0),
        .MDAINC(1'b0), .MDWDI(8'b0)
    );
    // VCO = 50 / 1 * 1 * 18 = 900 MHz; CLKOUT0 = 900 / 50 = 18 MHz.
    defparam pll.FCLKIN = "50";
    defparam pll.IDIV_SEL = 1;
    defparam pll.FBDIV_SEL = 1;
    defparam pll.MDIV_SEL = 18;
    defparam pll.MDIV_FRAC_SEL = 0;
    defparam pll.CLKFB_SEL = "INTERNAL";
    defparam pll.ODIV0_SEL = 50;
    defparam pll.ODIV0_FRAC_SEL = 0;
    defparam pll.CLKOUT0_EN = "TRUE";
    defparam pll.CLKOUT1_EN = "TRUE";
    defparam pll.ODIV1_SEL = 9; // 900 MHz / 9 = 100 MHz
    defparam pll.CLK1_IN_SEL = 1'b0;
    defparam pll.CLK1_OUT_SEL = 1'b0;
    defparam pll.CLKOUT2_EN = "FALSE";
    defparam pll.CLKOUT3_EN = "FALSE";
    defparam pll.CLKOUT4_EN = "FALSE";
    defparam pll.CLKOUT5_EN = "FALSE";
    defparam pll.CLKOUT6_EN = "FALSE";
    defparam pll.CLK0_IN_SEL = 1'b0;
    defparam pll.CLK0_OUT_SEL = 1'b0;
    defparam pll.ICP_SEL = 6'bxxxxxx; // Calculated by Gowin, as in generated IP
    defparam pll.LPF_RES = 3'bxxx;
    defparam pll.LPF_CAP = 2'b00;

    // UG306 requires observing a continuously asserted LOCK for >=2 ms.
    // Count using the independent input clock, not an unlocked PLL output.
    wire raw_ready = reset & pll_locked;
    reg [1:0] lock_sync = 0;
    reg [16:0] lock_count = 0;
    reg qualified = 0;
    always @(posedge clkin or negedge raw_ready) begin
        if (!raw_ready) begin
            lock_sync <= 0;
            lock_count <= 0;
            qualified <= 0;
        end else begin
            lock_sync <= {lock_sync[0], 1'b1};
            if (!lock_sync[1]) begin
                lock_count <= 0;
                qualified <= 0;
            end else if (!qualified) begin
                if (lock_count == 17'd99999)
                    qualified <= 1'b1;
                else
                    lock_count <= lock_count + 1'b1;
            end
        end
    end

    reg [2:0] release_pipe = 0;
    always @(posedge clkout_system or negedge qualified) begin
        if (!qualified) release_pipe <= 0;
        else release_pipe <= {release_pipe[1:0], 1'b1};
    end
    assign lock = release_pipe[2];

    // This is the EXISTING AON/RTC domain, not a LED scan clock.
    // 18 MHz / 512 = 35156.25 Hz, matching the old 20K clock unit.
    reg [8:0] rtc_div = 0 /* synthesis syn_preserve=1 */;
    always @(posedge clkout_system or negedge lock) begin
        if (!lock) rtc_div <= 0;
        else rtc_div <= rtc_div + 1'b1;
    end
    assign clkout_rtc = rtc_div[8];
endmodule
