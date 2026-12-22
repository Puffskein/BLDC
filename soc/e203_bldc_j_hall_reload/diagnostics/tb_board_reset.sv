`timescale 1ns/1ps
`default_nettype none
`define BL dut.u_soc.e203_soc_ins.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_perips.u_bldc
`define PLL dut.u_soc.clk_unit.pll
// Full SoC and firmware. Only the test clock generator is manipulated.
module tb_board_reset;
    reg clk50=0,rst=1;
    always #10 clk50=~clk50;
    wire [2:0] hp,lp;
    wire tx,cs,sck;
    wire [5:0] pads={hp,lp};
    e203_primer25k_pwm_top #(.MOTOR_OUTPUT_ENABLE(1)) dut (
        .clk50(clk50),.reset_btn(rst),.break_btn(1'b0),.uart_rx(1'b1),.uart_tx(tx),
        .hall_pad_i(3'b001),.hin_pad(hp),.lin_pad(lp),.adc_din_i(3'b000),
        .adc_nsel_o(cs),.adc_sck_o(sck));
    wire m=dut.u_soc.clk_motor_i;
    wire [6:0] groups={`BL.u_core.u_hall.rst_motor_ni,`BL.u_core.u_speed.rst_motor_ni,
        `BL.u_core.u_pwm.rst_motor_ni,`BL.u_core.u_irq.rst_motor_ni,`BL.u_core.rst_n,
        `BL.rst_m_n,`BL.u_cdc.rst_motor_link_no};
    wire root_n=`BL.u_cdc.u_motor_reset.release_meta_q;
    reg guard=0;
    integer lock_case;
    always @(pads) if(guard && pads!==0) $fatal(1,"pad activity after cut");
    initial begin
        lock_case=$test$plusargs("LOCK");
        #2000; rst=0;
        wait(`BL.u_core.running===1 && (|hp)===1 && (|lp)===1);
        @(negedge m); #0.1;
        if(groups!==7'h7f || (|hp)!==1 || (|lp)!==1) $fatal(1,"missing live phase");
        force `PLL.motor_oscillator=0;
        #1.1;
        if(lock_case) `PLL.inhibit_lock=1;
        else rst=1;
        #0.001;
        if({pads,groups,root_n,dut.u_soc.safe_async_ni,`BL.u_core.running}!==0)
            $fatal(1,"async cut did not reach pins and reset tree");
        guard=1;
        #401;
        if(lock_case) `PLL.inhibit_lock=0;
        else rst=0;
        // Wait for the clock unit and E203 reset generator to recover while
        // the motor clock remains stopped. No re-arming from LOCK alone.
        wait(`BL.u_cdc.reset_all_n===1'b1);
        #53;
        if({groups,root_n,pads,`BL.link_up}!==0) $fatal(1,"release with no mclk");
        @(negedge clk50);
        release `PLL.motor_oscillator;
        @(posedge m); #0.001;
        if({root_n,groups}!==8'h80) $fatal(1,"E1");
        @(posedge m); #0.001;
        if({root_n,groups}!==8'hff) $fatal(1,"E2");
        repeat(24) @(posedge m);
        if({pads,`BL.u_core.running,`BL.u_core.configured_q}!==0) $fatal(1,"stale run");
        $display("PASS BOARD RESET lock_loss=%0d active CPU, stopped motor, async cut, E1/E2, stale run absent",lock_case);
        $finish;
    end
    initial begin #9000000; $fatal(1,"watchdog");end
endmodule
`default_nettype wire
