`timescale 1ns/1ps
`default_nettype none
// Behavioral ADS7866 trio on the far side of example isolation delays.
// Timing is driven only from pin edges, independently of the host divider.
// The isolator delays below exercise timing margin, not a board specification.
module tb_ads7866;
    reg clk = 0, rst_n = 1;
    always #25 clk = ~clk;

    wire cs, sck, valid, error;
    wire [11:0] u, v, w;
    wire [2:0] din;
    bldc_ads7866 dut(
        .trigger_i(1'b0), .miss_o(),
        .clk_i(clk), .rst_ni(rst_n), .din_i(din),
        .nsel_o(cs), .sck_o(sck), .valid_o(valid), .error_o(error),
        .raw_u_o(u), .raw_v_o(v), .raw_w_o(w)
    );

    wire #21 adc_cs = cs;
    wire #33 adc_sck = sck;
    reg [2:0] sdo = 3'bzzz;
    assign #17 din[0] = sdo[0];
    assign #27 din[1] = sdo[1];
    assign #39 din[2] = sdo[2];
    reg [11:0] ain_u, ain_v, ain_w;
    reg [3:0] header_u, header_v, header_w;
    integer td = 140;
    always @(negedge adc_cs) begin : conversion
        reg [11:0] hu, hv, hw;
        integer edge_no;
        sdo <= #55 {header_w[3], header_v[3], header_u[3]};
        for (edge_no = 1; edge_no <= 16; edge_no = edge_no + 1) begin
            @(negedge adc_sck or posedge adc_cs);
            if (adc_cs) begin // asynchronously aborted by reset
                sdo <= #60 3'bzzz;
                disable conversion;
            end
            if (edge_no == 3) begin // sample-and-hold
                hu = ain_u;
                hv = ain_v;
                hw = ain_w;
            end
            if (edge_no <= 3)
                sdo <= #(td) {header_w[3-edge_no], header_v[3-edge_no], header_u[3-edge_no]};
            else if (edge_no < 16)
                sdo <= #(td) {hw[15-edge_no],hv[15-edge_no],hu[15-edge_no]};
            else
                sdo <= #60 3'bzzz;
        end
    end

    time previous = 0, started;
    integer rises, falls, checked = 0, pulses = 0;
    reg [35:0] last_data = 0;
    always @(posedge sck) if (rst_n) begin
        rises = rises + 1;
        if (cs || ($time - started != (rises * 1000 - 500)))
            $fatal(1, "SCK rising edge misplaced");
    end
    always @(negedge sck) if (rst_n) begin
        falls = falls + 1;
        if (cs || ($time - started != falls * 1000))
            $fatal(1, "SCK falling edge misplaced");
    end
    always @(negedge clk) begin
        if (rst_n && valid) begin
            pulses = pulses + 1;
            if (!cs || sck || $time - started != 16525)
                $fatal(1, "extra or misplaced result pulse");
            last_data = {w,v,u};
        end else if (rst_n && ({error,w,v,u} !== {1'b0,last_data}))
            $fatal(1, "data changed or error asserted outside result pulse");
    end

    task automatic check_frame(
        input [11:0] expected_u, expected_v, expected_w,
        input [11:0] bad_prefix
    );
        begin
            {header_w,header_v,header_u} = bad_prefix;
            {ain_w,ain_v,ain_u} = 36'd0;
            @(negedge cs);
            started = $time;
            if (previous && started-previous != 20000)
                $fatal(1,"frame period");
            previous = started;
            rises = 0;
            falls = 0;
            #2750;
            {ain_w,ain_v,ain_u} = {expected_w,expected_v,expected_u};
            #500;
            {ain_w,ain_v,ain_u} = 36'h123456789;
            @(posedge cs);
            #1;
            if (($time - started != 16501) || sck || rises != 16 || falls != 16)
                $fatal(1,"bad frame width or SCK count");
            if ({valid,error,w,v,u} !== {1'b1, |bad_prefix,expected_w,expected_v,expected_u})
                $fatal(1,"frame %0d got valid=%b err=%b W/V/U=%h/%h/%h",
                       checked,valid,error,w,v,u);
            #50;
            checked = checked + 1;
            if ({valid,error} !== 2'b00 || pulses != checked)
                $fatal(1,"strobe width or pulse count");
        end
    endtask

    integer i;
    initial begin
        if ($test$plusargs("vcd")) begin
            $dumpfile("ads7866.vcd");
            $dumpvars(0,tb_ads7866);
        end
        #3 rst_n = 0;
        #111 rst_n = 1;
        check_frame(12'h800,12'h7ff,12'h801,0);
        check_frame(12'h001,12'ha55,12'h5aa,0);
        // An all-zero stuck line passes the framing check. Rail codes
        // belong to the independent downstream signal plausibility check.
        check_frame(12'h000,12'hfff,12'h800,0);
        check_frame(12'h800,12'hfff,12'h070,12'h0f0); // V stuck high
        for (i = 0; i < 12; i = i + 1) begin
            td = i[0] ? 140 : 10;
            check_frame(12'd1 << i, ~(12'd1 << i), 12'h800 >> i, 12'd1 << i);
            check_frame(12'habc ^ i[11:0], 12'hf41 >> i, 12'h901, 0);
        end
        // Asynchronous reset in the middle of an active clock pulse.
        @(negedge cs);
        started = $time;
        rises = 0;
        falls = 0;
        #7781 rst_n = 0;
        #2;
        if ({cs,sck,valid,error,w,v,u} !== {4'b1000,36'd0})
            $fatal(1,"bad reset or partial frame published");
        previous = 0;
        last_data = 0;
        #116 rst_n = 1;
        check_frame(12'hca5,12'h155,12'h861,0);
        $display("PASS ADS7866: %0d frames at 50 kS/s x 3, timing, headers, rails and reset",checked);
        $finish;
    end
    initial #1000000 $fatal(1,"timeout");
endmodule
`default_nettype wire
