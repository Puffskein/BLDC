`timescale 1ns/1ps
`default_nettype none
// sys20 only. All magnitudes are ADC counts. ZERO is a session offset
// estimate, not a gain or current calibration. locked_i must be enforced
// externally by an independent output inhibit. Only request ZERO when the
// analog chain is powered, settled and known to carry no phase current.
module bldc_adc_guard #(
    parameter integer HOLD_COUNTS = 0,
    parameter integer REDUCE_COUNTS = 0,
    parameter integer TRIP_COUNTS = 0
) (
    input  wire        clk_i, rst_ni,
    input  wire        valid_i, error_i,
    input  wire [11:0] raw_u_i, raw_v_i, raw_w_i,
    input  wire        zero_i, locked_i, ack_i,
    output wire [11:0] zero_u_o, zero_v_o, zero_w_o,
    output reg  [11:0] peak_o,
    output wire [1:0]  level_o,
    output reg         ready_o, busy_o, calibrated_o, bad_o, trip_o,
    output reg  [15:0] seq_o,
    output wire        clean_o,
    // Observation only. The existing protection path never waits for tracing.
    output wire [11:0] trace_magnitude_o,
    output wire        trace_over_o, trace_rail_o, trace_stale_o
);
    // Diagnostic acceptance bands only. Reject near-rail readings and
    // require 64 consecutive quiet, midscale samples on each channel.
    localparam [11:0] ZERO_MIN = 12'd1792, ZERO_MAX = 12'd2304;
    localparam [11:0] SPAN_MAX = 12'd32;
    localparam [11:0] ADC_MIN = 12'd8, ADC_MAX = 12'd4087;
    // A configured trip must be reachable on both sides of the full
    // accepted zero range, before either rail guard takes over.
    localparam LIMITS_OK = (HOLD_COUNTS > 0) &&
                           (REDUCE_COUNTS > HOLD_COUNTS) &&
                           (TRIP_COUNTS > REDUCE_COUNTS) &&
                           (TRIP_COUNTS <= 1783);

    wire [11:0] sample [0:2];
    assign sample[0] = raw_u_i;
    assign sample[1] = raw_v_i;
    assign sample[2] = raw_w_i;
    reg [11:0] offset_q [0:2];
    assign zero_u_o = offset_q[0];
    assign zero_v_o = offset_q[1];
    assign zero_w_o = offset_q[2];

    reg [5:0] count_q;
    reg [17:0] sum_q [0:2];
    reg [11:0] min_q [0:2], max_q [0:2];
    wire [11:0] lo [0:2], hi [0:2], magnitude [0:2];
    wire [17:0] sum [0:2];
    wire [2:0] rail, noisy;
    genvar p;
    generate
        for (p=0; p<3; p=p+1) begin : g_phase
            assign rail[p] = (sample[p] < ADC_MIN) || (sample[p] > ADC_MAX);
            assign lo[p] = (sample[p] < min_q[p]) ? sample[p] : min_q[p];
            assign hi[p] = (sample[p] > max_q[p]) ? sample[p] : max_q[p];
            assign noisy[p] = (sample[p] < ZERO_MIN) || (sample[p] > ZERO_MAX) ||
                              ((hi[p] - lo[p]) > SPAN_MAX);
            assign sum[p] = sum_q[p] + {6'd0, sample[p]};
            assign magnitude[p] = (sample[p] >= offset_q[p]) ?
                sample[p] - offset_q[p] : offset_q[p] - sample[p];
        end
    endgenerate
    wire [11:0] uv = (magnitude[0] > magnitude[1]) ? magnitude[0] : magnitude[1];
    wire [11:0] worst = (uv > magnitude[2]) ? uv : magnitude[2];

    // A good frame on the 1024th clock wins over the watchdog. SEQ counts
    // every completed frame, including rejected frames, modulo 65536.
    reg [9:0] age_q;
    wire stale = ready_o && !valid_i && (&age_q);
    wire invalid = error_i || (valid_i && (|rail)) || stale;
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            age_q <= 0;
            ready_o <= 0;
            seq_o <= 0;
        end else begin
            if (valid_i) seq_o <= seq_o + 1'b1;
            if (invalid || valid_i) begin
                age_q <= 0;
                ready_o <= !invalid;
            end else if (ready_o) age_q <= age_q + 1'b1;
        end
    end

    integer k;
    wire start_zero = zero_i && locked_i && ready_o && !invalid && !trip_o;
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            count_q <= 0;
            calibrated_o <= 0;
            busy_o <= 0;
            bad_o <= 0;
            for (k=0; k<3; k=k+1) begin
                offset_q[k] <= 0;
                sum_q[k] <= 0;
                min_q[k] <= 0;
                max_q[k] <= 0;
            end
        end else if (start_zero) begin
            count_q <= 0;
            calibrated_o <= 0;
            busy_o <= 1;
            bad_o <= 0;
            for (k=0; k<3; k=k+1) begin
                sum_q[k] <= 18'd32; // +0.5 LSB before division by 64
                min_q[k] <= 12'hfff;
                max_q[k] <= 0;
            end
        end else if (invalid || zero_i || (busy_o && !locked_i) ||
                     (busy_o && valid_i && (|noisy))) begin
            busy_o <= 0;
            calibrated_o <= 0;
            if (busy_o || calibrated_o || zero_i) bad_o <= 1;
        end else if (busy_o && valid_i) begin
            count_q <= count_q + 1'b1;
            for (k=0; k<3; k=k+1) begin
                sum_q[k] <= sum[k];
                min_q[k] <= lo[k];
                max_q[k] <= hi[k];
                if (&count_q) offset_q[k] <= sum[k][17:6];
            end
            if (&count_q) begin
                calibrated_o <= 1;
                busy_o <= 0;
            end
        end
    end

    // ACK consumes the previous interval only. A concurrent new sample
    // belongs to the next interval. A trip requires reset, never an ACK.
    wire measure = valid_i && !invalid && calibrated_o;
    wire [1:0] severity = !LIMITS_OK || (worst >= TRIP_COUNTS[11:0]) ? 2'd3 :
                           (worst >= REDUCE_COUNTS[11:0]) ? 2'd2 :
                           (worst >= HOLD_COUNTS[11:0]) ? 2'd1 : 2'd0;
    assign trace_magnitude_o = worst;
    assign trace_over_o = measure && LIMITS_OK && severity == 2'd3;
    assign trace_rail_o = valid_i && (|rail);
    assign trace_stale_o = stale;
    reg [1:0] high_q;
    assign level_o = (!LIMITS_OK || !ready_o || !calibrated_o || trip_o) ?
                     2'd3 : high_q;
    // Qualify a *new* diagnostic request against both the old interval
    // and this clock's conversion/watchdog. ACK cannot hide a hot sample.
    reg quiet_q;
    always @(posedge clk_i or negedge rst_ni)
        if (!rst_ni) quiet_q <= 0;
        else if (invalid || !calibrated_o || start_zero) quiet_q <= 0;
        else if (measure) quiet_q <= severity == 2'd0;
    assign clean_o = quiet_q && !busy_o && !bad_o && !invalid &&
                     (level_o == 2'd0) && (!valid_i || severity == 2'd0);
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            peak_o <= 0;
            high_q <= 0;
            trip_o <= 0;
        end else begin
            if (start_zero) begin
                peak_o <= 0;
                high_q <= 0;
            end else if (measure) begin
                if (ack_i || worst > peak_o) peak_o <= worst;
                if (ack_i || severity > high_q) high_q <= severity;
            end else if (ack_i) begin
                peak_o <= 0;
                high_q <= 0;
            end
            if (!locked_i && ((level_o == 2'd3) || zero_i || invalid ||
                              (measure && (severity == 2'd3))))
                trip_o <= 1;
        end
    end
endmodule
`default_nettype wire
