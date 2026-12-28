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
`default_nettype wire
