`timescale 1ns/1ps
`default_nettype none
// Independent test of the static Board19 output mapping. Only this TB
// overrides the request wires. The timed test uses the unforced core.
module tb_pad_truth;
    reg [2:0] h, l;
    reg rst, trip, permit;
    wire [2:0] hp, lp;
    reg [5:0] expected;
    integer i;
    e203_primer25k_top dut (
        .clk50(1'b0), .reset_btn(rst), .break_btn(trip),
        .uart_rx(1'b1), .uart_tx(), .hall_pad_i(3'b001),
        .hin_pad(hp), .lin_pad(lp), .adc_din_i(3'b0),
        .adc_nsel_o(), .adc_sck_o()
    );
    initial begin
        force dut.hi_on = h;
        force dut.lo_on = l;
        force dut.drive_permit = permit;
        for (i=0; i<512; i=i+1) begin
            {permit, rst, trip, h, l} = i[8:0];
            #1;
            expected = (permit && !rst && !trip && !(|(h & l))) ? {h,l} : 6'b0;
            if (dut.pad_oe !== (permit && !rst && !trip) || {hp,lp} !== expected)
                $fatal(1,"pad mismatch permit=%b reset=%b trip=%b H=%b L=%b pins=%b/%b",
                    permit,rst,trip,h,l,hp,lp);
        end
        $display("PASS guarded pad truth table: 512 permission/reset/BREAK/request combinations");
        $finish;
    end
endmodule
`default_nettype wire
