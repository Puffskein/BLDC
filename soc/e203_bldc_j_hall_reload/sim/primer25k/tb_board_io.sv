`timescale 1ns/1ps
`default_nettype none
// Exhaust both Hall sources, GPIO3, S2 and every internal bridge request.
// Motor-mode instances in this testbench never drive physical pins.
module tb_board_io;
    reg s2;
    reg [3:0] diag;
    reg [2:0] pad, hi, lo;
    wire [2:0] hall [0:9], h [0:9], l [0:9];
    wire [9:0] trip, oe;
    genvar g;
    generate for (g=0; g<7; g=g+1) begin : profile
        // 0..3: all polarity encodings. 4/5: one invalid polarity each.
        // 6: diagnostic mode must override an explicit output enable.
        localparam integer HA = (g==4) ? -1 : (g/2)%2;
        localparam integer LA = (g==5) ? -1 : g%2;
        bldc_board_io #(.DIAGNOSTIC(g==6), .H_ACTIVE(HA), .L_ACTIVE(LA),
                        .MOTOR_OUTPUT_ENABLE(1)) dut (
            .s2_i(s2), .diag_gpio_i(diag), .hall_pad_i(pad),
            .hi_on_i(hi), .lo_on_i(lo), .hall_async_o(hall[g]),
            .break_async_o(trip[g]), .pad_oe_o(oe[g]), .hin_o(h[g]), .lin_o(l[g])
        );
    end endgenerate

    // Exercise actual defaults without overriding either polarity parameter.
    bldc_board_io defaults (
        .s2_i(s2), .diag_gpio_i(diag), .hall_pad_i(pad),
        .hi_on_i(hi), .lo_on_i(lo), .hall_async_o(hall[7]),
        .break_async_o(trip[7]), .pad_oe_o(oe[7]), .hin_o(h[7]), .lin_o(l[7])
    );
    bldc_board_io #(.DIAGNOSTIC(0)) locked (
        .s2_i(s2), .diag_gpio_i(diag), .hall_pad_i(pad),
        .hi_on_i(hi), .lo_on_i(lo), .hall_async_o(hall[8]),
        .break_async_o(trip[8]), .pad_oe_o(oe[8]), .hin_o(h[8]), .lin_o(l[8])
    );
    bldc_board_io #(.DIAGNOSTIC(0), .MOTOR_OUTPUT_ENABLE(1)) active_high_model (
        .s2_i(s2), .diag_gpio_i(diag), .hall_pad_i(pad),
        .hi_on_i(hi), .lo_on_i(lo), .hall_async_o(hall[9]),
        .break_async_o(trip[9]), .pad_oe_o(oe[9]), .hin_o(h[9]), .lin_o(l[9])
    );
    integer n,j,i;
    reg off;
    initial begin
        for (n=0; n<16384; n=n+1) begin
            {s2,diag,pad,hi,lo}=n[13:0];
            #1;
            if (oe!==10'b1_00000_1111) $fatal(1,"profile enable %d",n);
            for (j=4;j<=8;j=j+1) begin
                if ({h[j],l[j]}!==6'b0) $fatal(1,"disabled data %d",j);
                if (j==6 || j==7) begin
                    if ({trip[j],hall[j]}!=={s2|diag[3],diag[2:0]})
                        $fatal(1,"diagnostic routing %d",n);
                end else if ({trip[j],hall[j]}!=={1'b1,pad})
                    $fatal(1,"locked mode not tripped %d",j);
            end
            off=s2;
            for (i=0;i<3;i=i+1) if (hi[i] && lo[i]) off=1;
            if ({trip[9],hall[9]}!=={s2,pad} ||
                {h[9],l[9]}!==(off ? 6'b0 : {hi,lo}))
                $fatal(1,"default active-high model %d",n);
            for (j=0;j<4;j=j+1) begin
                if ({trip[j],hall[j]}!=={s2,pad}) $fatal(1,"external routing %d",n);
                for (i=0;i<3;i=i+1) begin
                    if (h[j][i]!==((!off && hi[i]) ? j[1] : !j[1]) ||
                        l[j][i]!==((!off && lo[i]) ? j[0] : !j[0]))
                        $fatal(1,"profile=%d leg=%d case=%d",j,i,n);
                end
            end
        end
        s2=1; diag=4'bxxxx; hi=3'bxxx; lo=3'bxxx; #1;
        if (trip!==10'h3ff || {h[9],l[9]}!==6'b0)
            $fatal(1,"S2 masked by uninitialized inputs");
        $display("PASS board IO combinations=%0d profiles=10 default=HH OE=0 locked_trip=1 S2 dominates unknown inputs",n);
        $finish;
    end
endmodule
`default_nettype wire
