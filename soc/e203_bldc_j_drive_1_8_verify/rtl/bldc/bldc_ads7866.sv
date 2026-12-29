`timescale 1ns/1ps
`default_nettype none
// Three ADS7866s with common active-low select and clock. TI SLAS465,
// Fig. 1 and pp. 17-20. Fixed clk_i = 20 MHz, SCK = 1 MHz in a burst,
// 20 us nominal between /CS falling edges. In trigger mode never truncate
// an active frame. Drop a colliding launch and report it to the guard.
// Channel 0/1/2 here are ADC U/V/W, independent of PWM pin order.
module bldc_ads7866 #(parameter integer SYNC_TRIGGER = 0) (
    input  wire        clk_i,
    input  wire        rst_ni,
    input  wire [2:0]  din_i,
    output reg         nsel_o,
    output reg         sck_o,
    output reg         valid_o,
    output reg         error_o,
    output reg  [11:0] raw_u_o,
    output reg  [11:0] raw_v_o,
    output reg  [11:0] raw_w_o,
    input  wire        trigger_i,
    output wire        miss_o
);
    assign miss_o = (SYNC_TRIGGER != 0) && trigger_i && !nsel_o;
    // Only the first stage sees the input pads. At each registered SCK
    // rise we consume the input sampled 2 sys clocks earlier, i.e. 400 ns
    // after the preceding SCK fall (or /CS fall for the first zero).
    // This interval must cover both isolators, pin delays and ADC tD.
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [2:0] din_meta_q, din_sync_q;
    always @(posedge clk_i or negedge rst_ni)
        if (!rst_ni) begin
            din_meta_q <= 3'b0;
            din_sync_q <= 3'b0;
        end else begin
            din_meta_q <= din_i;
            din_sync_q <= din_meta_q;
        end

    reg [3:0] div_q;
    reg [5:0] half_q;
    reg [15:0] u_q, v_q, w_q;
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            nsel_o <= 1'b1;
            sck_o <= 1'b0;
            valid_o <= 1'b0;
            error_o <= 1'b0;
            div_q <= 4'd0;
            half_q <= 6'd0;
            u_q <= 16'd0;
            v_q <= 16'd0;
            w_q <= 16'd0;
            raw_u_o <= 12'd0;
            raw_v_o <= 12'd0;
            raw_w_o <= 12'd0;
        end else begin
            valid_o <= 1'b0;
            error_o <= 1'b0;
            if ((SYNC_TRIGGER != 0) && nsel_o) begin
                div_q <= 0;
                half_q <= 6'd1;
                if (trigger_i) nsel_o <= 0;
            end else if (div_q == 4'd9) begin
                div_q <= 4'd0;
                half_q <= (half_q == 6'd39) ? 6'd0 : half_q + 1'b1;
                if (half_q == 6'd0) begin
                    nsel_o <= 1'b0;
                end else if (half_q <= 6'd32) begin
                    // /CS asserts the first zero. Falling edges 1..3
                    // launch zeros, #3 holds VIN, #4..15 launch D11..D0
                    // and #16 releases SDO. Capture BEFORE each fall.
                    sck_o <= half_q[0];
                    if (half_q[0]) begin
                        u_q <= {u_q[14:0], din_sync_q[0]};
                        v_q <= {v_q[14:0], din_sync_q[1]};
                        w_q <= {w_q[14:0], din_sync_q[2]};
                    end
                end else if (half_q == 6'd33) begin
                    nsel_o <= 1'b1;
                    // A one-clock end-of-frame strobe even on error.
                    // A stuck-low line looks like 0000, so consumers
                    // must also reject rail codes and missing frames.
                    valid_o <= 1'b1;
                    error_o <= |{u_q[15:12], v_q[15:12], w_q[15:12]};
                    raw_u_o <= u_q[11:0];
                    raw_v_o <= v_q[11:0];
                    raw_w_o <= w_q[11:0];
                end
            end else begin
                div_q <= div_q + 1'b1;
            end
        end
    end
endmodule
`default_nettype wire
