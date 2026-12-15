`timescale 1ns/1ps
`default_nettype none
// Motor clock only. The run path is for *logic simulation* with a known
// test pattern. Default builds are feedback-only, regardless of CPU writes.
module bldc_core #(
    parameter integer TIMEOUT_TICKS = 100000000,
    parameter integer SIM_RUN = 0
) (
    input wire clk_motor_i, rst_motor_ni,
    input wire cfg_valid_i, output wire cfg_ready_o, input wire [121:0] cfg_data_i,
    output reg cfg_done_o, output reg [3:0] cfg_result_o,
    input wire cmd_valid_i, output wire cmd_ready_o, input wire [2:0] cmd_opcode_i,
    input wire [31:0] cmd_arg_i, output reg cmd_done_o, output reg [3:0] cmd_result_o,
    input wire stop_req_i, output reg stop_ack_o,
    input wire snap_valid_i, output wire snap_ready_o,
    output reg snap_done_o, output reg [81:0] snap_data_o,
    input wire [2:0] hall_async_i, input wire break_async_i, safe_async_ni,
    output wire irq_motor_o, output wire [2:0] hi_on_o, lo_on_o
);
    localparam [2:0] START=0, SET_PHASE=1, CLEAR_IRQ=2, CLEAR_FAULT=3,
                     SET_IRQ_MASK=4, SW_FAULT=5;
    localparam [3:0] OK=0, INVALID=1, BUSY=2, BAD_STATE=3, ABORTED=4,
                     NOT_READY=5, FAULT_ACTIVE=6, PROTECTED=7, STALE=8;
    wire [15:0] psc=cfg_data_i[15:0], arr=cfg_data_i[31:16];
    wire [16:0] ccu=cfg_data_i[48:32], ccv=cfg_data_i[65:49], ccw=cfg_data_i[82:66];
    wire [11:0] dead=cfg_data_i[94:83];
    wire [1:0] align=cfg_data_i[96:95];
    wire [15:0] filt=cfg_data_i[112:97];
    wire sync_rect=cfg_data_i[113];
    wire [7:0] mask=cfg_data_i[121:114];
    reg configured, run, phase_valid, sync_q;
    reg [11:0] dead_q;
    reg [15:0] filt_q, enable_q;
    reg [7:0] mask_q;
    reg [5:0] phase;
    reg [3:0] faults;
    wire [15:0] cnt, active_arr, hall_seq, pending;
    wire [1:0] active_align;
    wire [2:0] hall, hi_req, lo_req, hi_drive, lo_drive;
    wire down, period_evt, update_slot, sample_valid, code_valid, hall_evt, invalid, hall_now;
    wire [31:0] ticks;
    wire speed_ok, timeout_flag, trip, released, trip_sync;
    wire conflict = |(hi_req & lo_req);
    wire [16:0] span = {1'b0,arr}+17'd1;
    wire cfg_bad = align==3 || ccu>span || ccv>span || ccw>span;
    wire resample = !configured || filt_q!=filt || mask_q!=mask;
    wire mode_change = resample || sync_rect!=sync_q || dead_q!=dead || align!=active_align;
    // Motor reads directly from the source's frozen mailbox until done.
    // Leave the request outstanding until an allowed full-period edge.
    wire refuse_mode = run && mode_change;
    assign cfg_ready_o = stop_req_i || cfg_bad || refuse_mode || update_slot;
    wire cfg_take = cfg_valid_i && cfg_ready_o;
    wire apply = cfg_take && !stop_req_i && !cfg_bad && !refuse_mode;
    wire rearm = apply && resample;
    bldc_hall u_hall (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni), .hall_async_i(hall_async_i),
        .cfg_apply_i(apply), .filter_ticks_next_i(filt), .valid_mask_next_i(mask),
        .hall_state_o(hall), .hall_sample_valid_o(sample_valid), .hall_code_valid_o(code_valid),
        .hall_update_evt_o(hall_evt), .hall_seq_o(hall_seq), .hall_invalid_o(invalid),
        .hall_change_now_o(hall_now));
    bldc_speed #(.TIMEOUT_TICKS(TIMEOUT_TICKS)) u_speed (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni), .clear_i(rearm),
        .hall_update_evt_i(hall_evt), .hall_code_valid_i(code_valid),
        .period_ticks_o(ticks), .valid_o(speed_ok), .timeout_o(timeout_flag));

    // Same counter and PWM implementation as the other team member's RTL.
    bldc_timer u_timer (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni),
        .run_i(run), .stop_i(stop_req_i), .cfg_apply_i(apply),
        .psc_next_i(psc), .arr_next_i(arr), .align_next_i(align),
        .count_o(cnt), .count_down_o(down), .count_step_o(), .period_evt_o(period_evt),
        .update_slot_o(update_slot), .arr_active_o(active_arr), .align_active_o(active_align));
    bldc_pwm u_pwm (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni), .run_i(run),
        .stop_i(stop_req_i), .count_i(cnt), .arr_i(active_arr), .align_i(active_align),
        .count_down_i(down), .cfg_apply_i(apply), .ccr_u_next_i(ccu),
        .ccr_v_next_i(ccv), .ccr_w_next_i(ccw), .sync_rect_next_i(sync_rect),
        .phase_cmd_i(phase), .pwm_raw_o(), .hi_req_o(hi_req), .lo_req_o(lo_req));

    // A commutation command references a specific confirmed Hall sample.
    // A same-edge update invalidates the old command before it can be used.
    assign cmd_ready_o = 1'b1;
    wire cmd_take = cmd_valid_i && cmd_ready_o;
    wire do_cmd = cmd_take && !stop_req_i;
    wire new_sw_fault = do_cmd && cmd_opcode_i==SW_FAULT;
    wire clear_fault = do_cmd && cmd_opcode_i==CLEAR_FAULT;
    wire clear_break = clear_fault && cmd_arg_i[0] && released;
    bldc_break u_break (
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni), .break_async_i(break_async_i),
        .clear_break_i(clear_break), .trip_o(trip), .released_o(released));
    bldc_cdc_sync u_trip_sync(clk_motor_i,rst_motor_ni,trip,trip_sync);
    // Wait for the captured break indication to fall before dropping its
    // sticky fault. No command automatically restarts the output.
    reg clearing_break;
    wire [3:0] active_faults = {conflict,new_sw_fault,invalid,trip_sync};
    wire [3:0] new_faults = active_faults & ~faults;
    wire [3:0] clear_faults = {clear_fault ? cmd_arg_i[3:1] : 3'b0,
                              clearing_break && released && !trip_sync};
    wire blocked = (|faults) || (|active_faults) || !released || clearing_break;
    wire stale = hall_now || rearm || cmd_arg_i[24:9]!=hall_seq || cmd_arg_i[8:6]!=hall;
    wire phase_req = do_cmd && cmd_opcode_i==SET_PHASE;
    wire phase_stale = phase_req && stale;
    // Limit simulated six-step requests to PWM / low return / disconnected.
    function automatic valid_phase(input [5:0] p);
        case (p)
            6'b00_11_01,6'b11_00_01,6'b00_01_11,6'b11_01_00,
            6'b01_00_11,6'b01_11_00: valid_phase=1;
            default: valid_phase=0;
        endcase
    endfunction
    wire [15:0] event_set = {9'b0,phase_stale,new_faults,hall_evt,period_evt};
    // Old snapshots cannot acknowledge a later Hall sample. Events can merge;
    // speed is derived from hardware timestamps, never from ISR count.
    wire [15:0] keep_hall = snap_data_o[15:0]!=hall_seq ? 16'h0002 : 16'b0;
    wire [15:0] irq_clear = do_cmd && cmd_opcode_i==CLEAR_IRQ ?
                             (cmd_arg_i[15:0] & ~keep_hall) : 16'b0;
    bldc_irq u_irq(
        .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni),
        .event_set_i(event_set), .enable_i(enable_q), .clear_i(irq_clear),
        .pending_o(pending), .irq_o(irq_motor_o));

    wire permit = SIM_RUN!=0 && rst_motor_ni && safe_async_ni && !break_async_i &&
                  !trip && !blocked && run && phase_valid && code_valid && !stop_req_i;
    genvar leg;
    generate for (leg=0; leg<3; leg=leg+1) begin: legs
        bldc_deadtime u_dead (
            .clk_motor_i(clk_motor_i), .rst_motor_ni(rst_motor_ni),
            .kill_i(!run || !phase_valid || blocked || stop_req_i || hall_now),
            .hi_req_i(hi_req[leg]), .lo_req_i(lo_req[leg]), .dead_ticks_i(dead_q),
            .hi_drive_o(hi_drive[leg]), .lo_drive_o(lo_drive[leg]));
    end endgenerate
    assign hi_on_o = permit ? hi_drive : 3'b0;
    assign lo_on_o = permit ? lo_drive : 3'b0;

    // Align the Hall observation to the registered speed and pending bits.
    // Even a continuously toggling input cannot starve a status request.
    reg [20:0] hall_observation;
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) hall_observation<=0;
        else if (rearm) hall_observation<=0;
        else hall_observation<={code_valid,sample_valid,hall,hall_seq};
    end
    assign snap_ready_o = 1'b1;
    always @(posedge clk_motor_i or negedge rst_motor_ni) begin
        if (!rst_motor_ni) begin
            cfg_done_o<=0; cfg_result_o<=0; cmd_done_o<=0; cmd_result_o<=0;
            stop_ack_o<=0; snap_done_o<=0; snap_data_o<=0;
            configured<=0; run<=0; phase_valid<=0; phase<=0; faults<=0;
            dead_q<=0; filt_q<=0; mask_q<=0; sync_q<=0; enable_q<=0;
            clearing_break<=0;
        end else begin
            cfg_done_o<=cfg_take; cmd_done_o<=cmd_take;
            stop_ack_o<=stop_req_i && !run && !(|hi_drive) && !(|lo_drive);
            snap_done_o<=snap_valid_i && snap_ready_o;
            if (snap_valid_i && snap_ready_o)
                snap_data_o<={timeout_flag,speed_ok,ticks,pending,4'b0,faults,trip_sync,
                              phase_valid,run,hall_observation};
            faults <= (faults & ~clear_faults) | active_faults;
            if (clear_break) clearing_break<=1;
            else if (!released || !trip_sync) clearing_break<=0;
            if (cfg_take)
                cfg_result_o<=stop_req_i ? ABORTED : cfg_bad ? INVALID : refuse_mode ? BAD_STATE : OK;
            if (apply) begin
                configured<=1; dead_q<=dead; sync_q<=sync_rect; filt_q<=filt; mask_q<=mask;
            end
            if (rearm || hall_now) phase_valid<=0;
            if (cmd_take) begin
                cmd_result_o<=OK;
                if (stop_req_i) cmd_result_o<=ABORTED;
                else case(cmd_opcode_i)
                    START: begin
                        if (SIM_RUN==0) cmd_result_o<=PROTECTED;
                        else if (blocked) cmd_result_o<=FAULT_ACTIVE;
                        else if (cfg_valid_i) cmd_result_o<=BUSY;
                        else if (!configured || !code_valid || !phase_valid || hall_now)
                            cmd_result_o<=NOT_READY;
                        else run<=1;
                    end
                    SET_PHASE: begin
                        if (stale) cmd_result_o<=STALE;
                        else if (!valid_phase(cmd_arg_i[5:0])) cmd_result_o<=INVALID;
                        else if (blocked) cmd_result_o<=FAULT_ACTIVE;
                        else if (!configured || !code_valid) cmd_result_o<=NOT_READY;
                        else begin phase<=cmd_arg_i[5:0]; phase_valid<=1; end
                    end
                    CLEAR_IRQ: ;
                    CLEAR_FAULT: if ((cmd_arg_i[0] && !released) ||
                                     (cmd_arg_i[1] && invalid) || (cmd_arg_i[3] && conflict))
                                     cmd_result_o<=FAULT_ACTIVE;
                    SET_IRQ_MASK: enable_q<=cmd_arg_i[15:0] & 16'h007f;
                    SW_FAULT: ;
                    default: cmd_result_o<=INVALID;
                endcase
            end
            if (stop_req_i || blocked) begin run<=0; phase_valid<=0; phase<=0; end
        end
    end
endmodule
`default_nettype wire
