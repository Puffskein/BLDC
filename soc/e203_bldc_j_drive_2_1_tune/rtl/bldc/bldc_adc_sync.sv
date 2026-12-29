`timescale 1ns/1ps
`default_nettype none
// Board19: 100 MHz fixed 10 kHz carrier, 20 MHz three-channel reader.
// A run rising edge and each registered wrap mark motor tick 0. Align five
// launches per frame. Slot 4 pre-triggers the NEXT frame's first sample.
// Idle uses the same cadence to allow ZERO with the bridge inhibited.
module bldc_adc_sync (
    input  wire clk_motor_i, rst_motor_ni, run_i, period_i,
    input  wire clk_bus_i, rst_bus_ni, frame_i,
    output wire trigger_o, fault_o, synced_o,
    output reg  motor_trip_o
);
    reg [10:0] tick_q;
    reg [2:0] slot_q;
    reg run_d_q, toggle_q, phase_fault_q;
    wire first = run_i && !run_d_q;
    wire last = (tick_q == 11'd1999);
    wire wrap = last && (slot_q == 3'd4);
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            tick_q <= 0;
            slot_q <= 0;
            run_d_q <= 0;
            toggle_q <= 0;
            phase_fault_q <= 0;
        end else begin
            run_d_q <= run_i;
            if (!run_i) phase_fault_q <= 0;
            else if (!first && (period_i != wrap)) phase_fault_q <= 1;
            if (first || (run_i && period_i)) begin
                tick_q <= 0;
                slot_q <= 0;
            end else begin
                tick_q <= last ? 0 : tick_q + 1'b1;
                if (last) slot_q <= wrap ? 0 : slot_q + 1'b1;
                // 18.16 us from the registered boundary. Allow two-stage
                // CDC + edge detect (100..150 ns) and 3 us CS -> hold.
                if (tick_q == 11'd1814) toggle_q <= ~toggle_q;
            end
        end
    end

    // Independent return path. A stalled sys20 cannot evaluate its own
    // watchdog. In motor100, require evidence of a completed conversion
    // before START and at least one every 39 us, including rephasing.
    // Only timing is checked here. The bus guard checks the actual data.
    reg beat_q;
    always @(posedge clk_bus_i or negedge rst_bus_ni)
        if (!rst_bus_ni) beat_q <= 0;
        else if (frame_i) beat_q <= ~beat_q;
    wire beat_sync;
    bldc_cdc_sync u_beat (
        .clk_i(clk_motor_i), .rst_ni(rst_motor_ni), .async_i(beat_q), .sync_o(beat_sync));
    reg beat_d_q, alive_q;
    reg [11:0] silence_q;
    wire fresh = beat_sync != beat_d_q;
    wire absent = (silence_q >= 12'd3899);
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            beat_d_q <= 0;
            alive_q <= 0;
            silence_q <= 0;
            motor_trip_o <= 0;
        end else begin
            beat_d_q <= beat_sync;
            if (fresh) begin
                silence_q <= 0;
                alive_q <= 1;
            end else if (!absent) silence_q <= silence_q + 1'b1;
            else alive_q <= 0;
            if ((run_i && !fresh && (!alive_q || absent)) || phase_fault_q)
                motor_trip_o <= 1;
        end
    end
    wire evt_sync, phase_fault;
    // Register the source before crossing back to sys20.
    reg report_q;
    always @(posedge clk_motor_i or negedge rst_motor_ni)
        if (!rst_motor_ni) report_q <= 0;
        else report_q <= phase_fault_q || motor_trip_o || absent;
    bldc_cdc_sync u_evt (
        .clk_i(clk_bus_i), .rst_ni(rst_bus_ni), .async_i(toggle_q), .sync_o(evt_sync));
    bldc_cdc_sync u_fault (
        .clk_i(clk_bus_i), .rst_ni(rst_bus_ni), .async_i(report_q), .sync_o(phase_fault));
    reg evt_d_q, seen_q, good_q;
    reg [9:0] age_q;
    // Nominal spacing is 400 sys20 clocks. The one rephase on START
    // permits 18.16..38.16 us. A missing 20 us launch exceeds this bound.
    wire timeout = age_q >= 10'd779;
    wire early_evt = seen_q && trigger_o && age_q < 10'd359;
    assign trigger_o = evt_sync ^ evt_d_q;
    assign fault_o = phase_fault || timeout || early_evt;
    assign synced_o = good_q && !fault_o;
    always @(posedge clk_bus_i or negedge rst_bus_ni) begin
        if (!rst_bus_ni) begin
            evt_d_q <= 0;
            seen_q <= 0;
            good_q <= 0;
            age_q <= 0;
        end else begin
            evt_d_q <= evt_sync;
            if (trigger_o) begin
                age_q <= 0;
                seen_q <= 1;
            end else if (!timeout) age_q <= age_q + 1'b1;
            if (fault_o) good_q <= 0;
            else if (trigger_o && seen_q) good_q <= 1;
        end
    end
endmodule

// Read-only observer for the fixed Board19 profile. The ADC takes its
// sample at falling SCK #3. Detect that edge in motor100, independently
// of the conversion-complete interrupt 13.5 us later. The observation
// edge is 20..30 ns after the on-chip falling edge, not a measurement
// of isolator, ADC, gate-driver or analogue settling delays.
module bldc_capture (
    input  wire clk_motor_i, rst_motor_ni, run_i, period_i,
    input  wire [20:0] hall_i,  // phase valid, Hall valid, CBA, sequence
    input  wire [2:0] hi_i, lo_i,
    input  wire permit_i,
    input  wire clk_bus_i, rst_bus_ni, cs_i, sck_i, frame_i, fault_i,
    output wire [47:0] capture_o
);
    // Only registered sys20 pins feed these synchronizers. CS is low
    // for a half microsecond before SCK starts and after its last fall.
    wire cs, sck;
    bldc_cdc_sync u_cs (.clk_i(clk_motor_i), .rst_ni(rst_motor_ni),
                         .async_i(cs_i), .sync_o(cs));
    bldc_cdc_sync u_sck (.clk_i(clk_motor_i), .rst_ni(rst_motor_ni),
                          .async_i(sck_i), .sync_o(sck));
    reg sck_d_q, run_d_q, copy_q, token_q;
    reg [1:0] falls_q;
    reg [13:0] position_q;
    wire falling = sck_d_q && !sck;
    // Elapsed 10 ns ticks since registered start/period, not the
    // fractional 0..7499 compare counter. Free-running when stopped.
    wire boundary = run_i && (!run_d_q || period_i);
    wire [13:0] position = boundary ? 14'd0 : position_q;
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            sck_d_q <= 0;
            run_d_q <= 0;
            falls_q <= 0;
            copy_q <= 0;
            token_q <= 0;
            position_q <= 0;
        end else begin
            run_d_q <= run_i;
            if (boundary) position_q <= 14'd1;
            else if (position_q == 14'd9999) position_q <= 0;
            else position_q <= position_q + 1'b1;
            sck_d_q <= sck;
            if (cs) falls_q <= 0;
            else if (falling && falls_q != 2'd3) falls_q <= falls_q + 1'b1;
            copy_q <= !cs && falling && falls_q == 2'd2;
            if (copy_q) token_q <= ~token_q;
        end
    end
    // The first sample stage, including asynchronously inhibited drive
    // commands, fans out only to the observation bundle. No diagnostic
    // bit returns to the PWM, STOP, BREAK or ADC protection circuitry.
    (* syn_preserve = 1 *) reg [42:0] epoch_q;
    reg [42:0] held_q;
    always @(posedge clk_motor_i) begin
        epoch_q <= {hall_i[20],position,run_i,permit_i,lo_i,hi_i,hall_i[19:0]};
        if (copy_q) held_q <= epoch_q;
    end

    // Bundled transfer, fully timed between related PLL clocks. held_q
    // is stable from token launch until the next sample (~20 us later).
    // Only a fresh token in this CS epoch's expected window qualifies.
    // At 20 MHz SCK#3 falls at clock 60, and the synchronized event is
    // consumed at 63 (age=62). Missed or duplicate events fail closed.
    wire token;
    bldc_cdc_sync u_token (.clk_i(clk_bus_i), .rst_ni(rst_bus_ni),
                           .async_i(token_q), .sync_o(token));
    reg token_d_q, got_q, reject_q;
    reg [6:0] age_q;
    reg [42:0] bus_q;
    wire arrived = token != token_d_q;
    always @(posedge clk_bus_i or negedge rst_bus_ni) begin
        if (!rst_bus_ni) begin
            token_d_q <= 0;
            got_q <= 0;
            reject_q <= 0;
            age_q <= 0;
        end else begin
            token_d_q <= token;
            if (cs_i) begin
                age_q <= 0;
                got_q <= 0;
                reject_q <= 0;
            end else begin
                if (!(&age_q)) age_q <= age_q + 1'b1;
                if (fault_i || (arrived && (got_q || age_q[6:1] != 6'd31)))
                    reject_q <= 1;
                if (arrived) got_q <= 1;
            end
        end
    end
    always @(posedge clk_bus_i) if (arrived) bus_q <= held_q;
    wire [13:0] elapsed = bus_q[41:28];
    wire [2:0] slot = elapsed >= 14'd8000 ? 3'd4 :
                      elapsed >= 14'd6000 ? 3'd3 :
                      elapsed >= 14'd4000 ? 3'd2 :
                      elapsed >= 14'd2000 ? 3'd1 : 3'd0;
    wire fresh = frame_i && cs_i && got_q && !reject_q && !fault_i && !arrived;
    assign capture_o = fresh ? {1'b0,bus_q[42],1'b1,slot,bus_q[41:0]} : 48'd0;
endmodule
`default_nettype wire
