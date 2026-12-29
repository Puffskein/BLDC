`timescale 1ns/1ps
`default_nettype none
// O13, 4 KiB. Bus completion is independent of asynchronous motor completion.
// Response buffering uses the CPU reset. A motor-only reset must not strand ICB.
module bldc_regs (
    input  wire [47:0] capture_i,
    input  wire [2:0] adc_din_i,
    output wire       adc_nsel_o, adc_sck_o,
    output wire adc_trip_o,
    input wire adc_launch_i, adc_fault_i, adc_synced_i, drive_sync_i,
    output wire adc_frame_o,
    input wire clk_bus_i, rst_bus_ni, rst_bus_link_ni, link_up_i, irq_i,
    input wire icb_cmd_valid_i, output wire icb_cmd_ready_o,
    input wire [31:0] icb_cmd_addr_i, icb_cmd_wdata_i,
    input wire [3:0] icb_cmd_wmask_i, input wire icb_cmd_read_i,
    output reg icb_rsp_valid_o, input wire icb_rsp_ready_i,
    output reg [31:0] icb_rsp_rdata_o, output reg icb_rsp_err_o,
    output reg cfg_valid_o, input wire cfg_ready_i, cfg_done_i,
    output reg [102:0] cfg_data_o, input wire [3:0] cfg_result_i,
    output reg cmd_valid_o, input wire cmd_ready_i, cmd_done_i,
    output reg [2:0] cmd_opcode_o, output reg [24:0] cmd_arg_o,
    input wire [3:0] cmd_result_i,
    output reg snap_valid_o, input wire snap_ready_i, snap_done_i,
    input wire [81:0] snap_data_i,
    output reg stop_req_o, input wire stop_ack_i
);
    localparam integer DT_W = 12;
    `include "bldc_defs.svh"
    localparam [11:0] ID=0, STATUS=4, FLAGS=8, RESULT=12,
        RATE=16, CCR_U=20, CCR_V=24, CCR_W=28, MODE=32, HALL_CFG=36,
        COMMIT=40, ARG=44, CMD=48, SNAP_REQ=52, STOP=56, SEQ=60, APPLIED=64,
        SNAP0=68, SNAP1=72, TICKS=76, SPEED=80,
        ADC_STAT=84, ADC_U=88, ADC_V=92, ADC_W=96, ADC_ZERO=100,
        ADC_LIMIT=104, ADC_PEAK=108, TEST_CTRL=112, TEST_STAT=116,
        GUARD_CTRL=120, GUARD_STAT=124, TUNE=12'h0e4;
    // The three converters, guard and register snapshot are all on sys20.
    // One command per STOP handshake. A DRYRUN can never be promoted to a
    // drive session. The motor domain accepts the mode with CMD_START.
    // Neither these readbacks nor any software bit can override a trip.
    reg guard_armed, forced_test_q;
    reg start_used_q, drive_request_q;
    wire inject_error, adc_clean;
    wire [31:0] test_stat;
    wire [11:0] trace_mag;
    wire trace_over, trace_rail, trace_stale;
    wire adc_frame, adc_err, adc_ready, adc_busy, adc_cal, adc_bad;
    wire [11:0] au,av,aw,zu,zv,zw,adc_peak;
    wire [15:0] adc_seq;
    wire [1:0] adc_level;
    wire start_zero, take_interval;
    // At 20 MHz allow 25 ms between control-loop interval reads. The
    // ADC frame watchdog runs independently of this controller watchdog.
    // A missing CPU cannot leave the last applied duty running.
    reg [18:0] control_age_q;
    wire control_expired = drive_request_q && control_age_q == 19'd499999;
    always @(posedge clk_bus_i or negedge rst_bus_ni)
        if (!rst_bus_ni) control_age_q <= 0;
        else if (!drive_request_q || take_interval || adc_trip_o) control_age_q <= 0;
        else if (!control_expired) control_age_q <= control_age_q + 1'b1;
    wire adc_miss;
    wire sync_error = adc_fault_i || adc_miss ||
                      ((guard_armed || adc_busy || adc_cal) && !adc_synced_i);
    reg sync_error_q;
    // Invalidate zero on loss of timing. Keep the diagnostic until
    // an explicit ZERO with healthy timing, even after recovery.
    always @(posedge clk_bus_i or negedge rst_bus_ni)
        if (!rst_bus_ni) sync_error_q <= 0;
        else if (sync_error) sync_error_q <= 1;
        else if (start_zero && adc_ready && !adc_trip_o) sync_error_q <= 0;
    assign adc_frame_o = adc_frame;
    bldc_ads7866 #(.SYNC_TRIGGER(1)) u_adc (
        .clk_i(clk_bus_i), .rst_ni(rst_bus_link_ni), .din_i(adc_din_i),
        .trigger_i(adc_launch_i), .miss_o(adc_miss),
        .nsel_o(adc_nsel_o), .sck_o(adc_sck_o),
        .valid_o(adc_frame), .error_o(adc_err), .raw_u_o(au), .raw_v_o(av), .raw_w_o(aw)
    );
    bldc_adc_guard #(.HOLD_COUNTS(160), .REDUCE_COUNTS(240), .TRIP_COUNTS(600)) u_guard (
        .clk_i(clk_bus_i), .rst_ni(rst_bus_ni), .valid_i(adc_frame),
        .error_i(adc_err || sync_error || !rst_bus_link_ni || !link_up_i ||
                 inject_error || control_expired),
        .raw_u_i(au), .raw_v_i(av), .raw_w_i(aw), .zero_i(start_zero),
        .locked_i(!guard_armed), .ack_i(take_interval),
        .zero_u_o(zu), .zero_v_o(zv), .zero_w_o(zw),
        .peak_o(adc_peak), .level_o(adc_level), .ready_o(adc_ready),
        .busy_o(adc_busy), .calibrated_o(adc_cal), .bad_o(adc_bad),
        .trip_o(adc_trip_o), .seq_o(adc_seq), .clean_o(adc_clean),
        .trace_magnitude_o(trace_mag), .trace_over_o(trace_over),
        .trace_rail_o(trace_rail), .trace_stale_o(trace_stale)
    );
    reg [11:0] raw_u,raw_v,raw_w;
    reg frame_err;
    reg [23:0] buf_u,buf_v,buf_w;
    reg [11:0] buf_peak;
    reg [12:0] rate_k;
    reg [31:0] argument;
    reg [16:0] u, v, w;
    reg [18:0] mode;
    reg [23:0] hall_cfg;
    reg [15:0] accept_seq, done_seq, applied_seq;
    reg [3:0] cfg_result, cmd_result;
    reg cfg_busy, cmd_busy, snap_busy, snap_ok, applied_ok, stopping;
    reg [7:0] flags;
    wire guard_idle = !stopping && !cfg_busy && !cmd_busy && cfg_ready_i && cmd_ready_i;
    wire guard_eligible = guard_idle && adc_clean && adc_synced_i && !sync_error_q;
    wire pad_locked = !(drive_request_q && drive_sync_i && guard_armed &&
                        !adc_trip_o && !stopping && link_up_i && rst_bus_link_ni);
    wire [31:0] guard_stat = {12'ha21,adc_peak,1'b0,forced_test_q,pad_locked,
                              adc_level,adc_trip_o,guard_eligible,guard_armed};
    wire [11:0] addr = icb_cmd_addr_i[11:0];
    wire [31:0] mask = {{8{icb_cmd_wmask_i[3]}},{8{icb_cmd_wmask_i[2]}},
                        {8{icb_cmd_wmask_i[1]}},{8{icb_cmd_wmask_i[0]}}};
    wire [31:0] wd = icb_cmd_wdata_i & mask;
    // STARTUP-only policy. The monitor and the hard cutoff keep their
    // fixed thresholds. Tuning never changes ADC qualification or BREAK.
    reg [7:0] tune_hold_q;
    reg [8:0] tune_reduce_q;
    wire tune_idle = guard_idle && pad_locked && !guard_armed && !adc_trip_o &&
                     !start_used_q && !drive_request_q && !forced_test_q &&
                     !test_stat[0] && !adc_busy && !snap_busy;
    wire tune_valid = (icb_cmd_wmask_i == 4'hf) && !(|wd[31:25]) && !(|wd[15:8]) &&
                      wd[7:0] != 0 && wd[7:0] <= 8'd239 &&
                      {1'b0,wd[7:0]} < wd[24:16] && wd[24:16] <= 9'd399;
    // Sample the same pre-ACK interval for both policies. No second read
    // is needed, and an ADC frame at this edge belongs to the next one.
    wire [1:0] legacy_level = guard_armed ? adc_level : 2'd3;
    wire [1:0] startup_level = legacy_level == 2'd3 ? 2'd3 :
                               adc_peak >= {3'b0,tune_reduce_q} ? 2'd2 :
                               adc_peak >= {4'b0,tune_hold_q} ? 2'd1 : 2'd0;
    // Read-only records on sys20. Bit 15 is valid. Fields come from ONE
    // sys20 edge even when the ADC, STOP, CCR ACK and IRQ coincide.
    // Packing low to high: meta, {zero,raw} x U/V/W, {post-trip,CCR}.
    localparam [11:0] T_TRIP=12'h080, T_BAD=12'h094, T_MAX=12'h0a8;
    reg [121:0] trace_trip_q, trace_bad_q, trace_max_q;
    wire trace_addr = addr >= T_TRIP && addr <= 12'h0b8;
    function automatic [31:0] trace_word(input [121:0] record_i, input [4:0] n);
        begin
            case (n)
                0: trace_word=record_i[31:0];
                1: trace_word={8'b0,record_i[55:32]};
                2: trace_word={8'b0,record_i[79:56]};
                3: trace_word={8'b0,record_i[103:80]};
                4: trace_word={14'b0,record_i[121:104]};
                default: trace_word=0;
            endcase
        end
    endfunction
    // Two stopped-only event windows. Selection is diagnostic only.
    wire [31:0] hist_a, hist_b, hist_z0, hist_z1;
    wire [127:0] hist_row;
    wire hist_addr = addr >= 12'h0c0 && addr <= 12'h0e0;
    wire hist_locked = !guard_armed && pad_locked && !hist_a[31];
    reg [31:0] rd;
    reg bad;
    always @* begin
        rd = 0;
        bad = 0;
        case (addr)
            ID:       begin rd = 32'h424c4402; bad = !icb_cmd_read_i; end
            STATUS:   begin rd = {24'b0,irq_i,applied_ok,snap_ok,stopping,
                                  snap_busy,cmd_busy,cfg_busy,link_up_i}; bad = !icb_cmd_read_i; end
            FLAGS:    rd = {24'b0,flags};
            RESULT:   begin rd = {24'b0,cmd_result,cfg_result}; bad = !icb_cmd_read_i; end
            RATE:     begin rd = {19'b0,rate_k}; bad = !icb_cmd_read_i && |wd[31:13]; end
            CCR_U:    rd = {15'b0,u};
            CCR_V:    rd = {15'b0,v};
            CCR_W:    rd = {15'b0,w};
            MODE:     rd = {13'b0,mode};
            HALL_CFG: rd = {8'b0,hall_cfg};
            ARG:      rd = argument;
            // Decode all enabled bits. For example 0x08 must never alias START.
            CMD:      bad = icb_cmd_read_i || (icb_cmd_wmask_i[0] && (wd >= 32'd6 || wd == 0));
            COMMIT, SNAP_REQ, STOP: bad = icb_cmd_read_i;
            SEQ:      begin rd = {done_seq,accept_seq}; bad = !icb_cmd_read_i; end
            APPLIED:  begin rd = {16'b0,applied_seq}; bad = !icb_cmd_read_i; end
            SNAP0:    begin rd = snap_data_i[31:0]; bad = !icb_cmd_read_i; end
            SNAP1:    begin rd = {16'b0,snap_data_i[47:32]}; bad = !icb_cmd_read_i; end
            TICKS:    begin rd = snap_data_i[79:48]; bad = !icb_cmd_read_i; end
            SPEED:    begin rd = {30'b0,snap_data_i[81:80]}; bad = !icb_cmd_read_i; end
            12'h0c0: begin rd=hist_a; bad=!icb_cmd_read_i; end
            12'h0c4: begin rd=hist_b; bad=!icb_cmd_read_i; end
            12'h0c8: begin rd=hist_z0; bad=!icb_cmd_read_i || !hist_locked; end
            12'h0cc: begin rd=hist_z1; bad=!icb_cmd_read_i || !hist_locked; end
            12'h0d0: bad=icb_cmd_read_i || !hist_locked || icb_cmd_wmask_i!=4'hf || |wd[31:6];
            12'h0d4: begin rd=hist_row[31:0]; bad=!icb_cmd_read_i || !hist_locked; end
            12'h0d8: begin rd=hist_row[63:32]; bad=!icb_cmd_read_i || !hist_locked; end
            12'h0dc: begin rd=hist_row[95:64]; bad=!icb_cmd_read_i || !hist_locked; end
            12'h0e0: begin rd=hist_row[127:96]; bad=!icb_cmd_read_i || !hist_locked; end
            ADC_STAT: begin
                rd = {adc_seq,5'b0,(sync_error_q || sync_error),adc_synced_i,
                      frame_err,pad_locked,adc_level,adc_trip_o,
                      adc_bad,adc_cal,adc_busy,adc_ready};
                bad = !icb_cmd_read_i;
            end
            ADC_U: begin rd = {8'b0,buf_u}; bad = !icb_cmd_read_i; end
            ADC_V: begin rd = {8'b0,buf_v}; bad = !icb_cmd_read_i; end
            ADC_W: begin rd = {8'b0,buf_w}; bad = !icb_cmd_read_i; end
            ADC_PEAK: begin rd = {20'b0,buf_peak}; bad = !icb_cmd_read_i; end
            ADC_LIMIT: begin
                rd = {4'b0,adc_peak,12'b0,startup_level,legacy_level};
                bad = !icb_cmd_read_i;
            end
            TUNE: begin
                rd = {7'b0,tune_reduce_q,8'b0,tune_hold_q};
                bad = !icb_cmd_read_i && !(tune_idle && tune_valid);
            end
            ADC_ZERO: bad = icb_cmd_read_i || wd != 32'd1;
            // Word writes only. A fresh run requires an explicit private
            // reset, including after a completed test. Neither clears S2.
            TEST_CTRL: bad = icb_cmd_read_i || icb_cmd_wmask_i != 4'hf ||
                             (|wd[31:1]) || (wd[0] && ((|test_stat[1:0]) || guard_armed));
            TEST_STAT: begin rd = test_stat; bad = !icb_cmd_read_i; end
            GUARD_CTRL: bad = icb_cmd_read_i || icb_cmd_wmask_i != 4'hf ||
                              wd < 32'd1 || wd > 32'd4;
            GUARD_STAT: bad = !icb_cmd_read_i;
            default: begin
                bad = !trace_addr || !icb_cmd_read_i;
                if (addr < T_BAD) rd = trace_word(trace_trip_q, addr[6:2]);
                else if (addr < T_MAX) rd = trace_word(trace_bad_q, addr[6:2]-5'd5);
                else rd = trace_word(trace_max_q, addr[6:2]-5'd10);
            end
        endcase
        // Validate the full O13 window even when the slave is used standalone.
        if (icb_cmd_addr_i[31:12] != 20'h10040 || addr[1:0] != 0) bad = 1;
        if ((!rst_bus_link_ni || !link_up_i) && addr != STATUS && addr != ID &&
            addr != GUARD_CTRL && addr != GUARD_STAT && !trace_addr && !hist_addr) bad = 1;
        if (!icb_cmd_read_i) begin
            case (addr)
                CCR_U, CCR_V, CCR_W: if (|wd[31:17]) bad = 1;
                MODE: if (|(wd & ~32'h0007_0fff)) bad = 1;
                HALL_CFG: if (|wd[31:24]) bad = 1;
                COMMIT, SNAP_REQ, STOP: if (|wd[31:1]) bad = 1;
                default: ;
            endcase
        end
        // The mailbox may acquire a new result during the return-to-zero
        // handshake. Only expose it after the transaction is complete.
        if (!snap_ok && (addr==SNAP0 || addr==SNAP1 || addr==TICKS || addr==SPEED))
            rd = 0;
    end
    assign icb_cmd_ready_o = rst_bus_ni && (!icb_rsp_valid_o || icb_rsp_ready_i);
    wire take = icb_cmd_valid_i && icb_cmd_ready_o;
    wire wr = take && !icb_cmd_read_i && !bad && (|mask);
    always @(posedge clk_bus_i or negedge rst_bus_ni) begin
        if (!rst_bus_ni) begin
            tune_hold_q <= 8'd160;
            tune_reduce_q <= 9'd240;
        end else if (wr && addr==TUNE) begin
            tune_hold_q <= wd[7:0];
            tune_reduce_q <= wd[24:16];
        end
    end
    // The synthetic guard has no write path to the live ADC, BREAK, any
    // mailbox, or PWM. Only the read-only test report returns to the CPU.
    bldc_adc_selftest u_selftest (
        .clk_i(clk_bus_i), .rst_ni(rst_bus_ni), .pad_locked_i(1'b1),
        .start_i(wr && addr==TEST_CTRL && wd[0]),
        .clear_i(wr && addr==TEST_CTRL && !wd[0]), .status_o(test_stat)
    );
    // ADC_STAT captures all channels and zeros atomically. Normal reads do
    // not clear peaks. ADC_LIMIT consumes an interval for the controller only.
    assign start_zero = wr && addr==ADC_ZERO && adc_synced_i && !sync_error &&
                        !guard_armed && !adc_trip_o;
    assign take_interval = take && icb_cmd_read_i && !bad && addr==ADC_LIMIT &&
                           guard_armed && !adc_trip_o;
    always @(posedge clk_bus_i or negedge rst_bus_ni) begin
        if (!rst_bus_ni) begin
            raw_u<=0; raw_v<=0; raw_w<=0; frame_err<=0;
            buf_u<=0; buf_v<=0; buf_w<=0; buf_peak<=0;
        end else begin
            if (adc_frame) begin
                raw_u<=au; raw_v<=av; raw_w<=aw; frame_err<=adc_err;
            end
            if (take && icb_cmd_read_i && !bad && addr==ADC_STAT) begin
                buf_u<={zu,raw_u}; buf_v<={zv,raw_v}; buf_w<={zw,raw_w};
                buf_peak<=adc_peak;
            end
        end
    end
    wire [31:0] merged = (rd & ~mask) | wd;
    always @(posedge clk_bus_i or negedge rst_bus_ni) begin
        if (!rst_bus_ni) begin
            icb_rsp_valid_o <= 0; icb_rsp_err_o <= 0; icb_rsp_rdata_o <= 0;
        end else if (icb_cmd_ready_o) begin
            icb_rsp_valid_o <= take;
            if (take) begin
                icb_rsp_err_o <= bad;
                icb_rsp_rdata_o <= bad || !icb_cmd_read_i ? 0 :
                                   (addr==GUARD_STAT ? guard_stat : rd);
            end
        end
    end
    // Capture the source-owned frozen bundle on acceptance, before req rises.
    // Shadows may change immediately. Busy remains high through CDC cleanup.
    wire commit = wr && addr==COMMIT && wd[0];
    wire guard_write = wr && addr==GUARD_CTRL;
    wire dry_start = guard_write && wd==32'd2;
    wire drive_start = guard_write && wd==32'd4;
    wire guarded_start = dry_start || drive_start;
    wire command = (wr && addr==CMD && icb_cmd_wmask_i[0]) || guarded_start;
    wire request = wr && addr==SNAP_REQ && wd[0];
    wire stop = wr && addr==STOP && wd[0];
    // Validate the frozen *applied* payload for a real START. A later
    // write to a shadow register cannot qualify an older, unsafe bank.
    wire drive_profile = rate_k == 13'd3750 && mode == 19'd100 && hall_cfg == 24'h7e0004;
    wire drive_commit_ok = drive_profile && u == v && v == w && u <= 17'd1500;
    reg initial_profile_q;
    wire drive_cfg_ok = applied_ok && initial_profile_q && cfg_result == 0;
    wire reject_cfg = commit && (cfg_busy || !cfg_ready_i || stopping ||
                                 (drive_request_q && !drive_commit_ok));
    wire reject_cmd = command && (cmd_busy || !cmd_ready_i || stopping ||
                                  (guarded_start && (!guard_armed || !guard_eligible ||
                                                     start_used_q || test_stat[0])) ||
                                  (drive_start && !drive_cfg_ok));
    wire reject_snap = request && (snap_busy || !snap_ready_i);
    wire reject_stop = stop && (stopping || !link_up_i);
    // Drain old CFG/CMD while STOP stays high, then wait for both levels low.
    wire stop_done = stopping && !stop_req_o && !stop_ack_i;
    // The test error enters the live guard just like a failed conversion,
    // even during a CFG/CMD handshake. STOP and link reset preserve the trip.
    assign inject_error = guard_write && wd==32'd3 && guard_armed && !adc_trip_o &&
                          rst_bus_link_ni && link_up_i;
    always @(posedge clk_bus_i or negedge rst_bus_ni) begin
        if (!rst_bus_ni) begin
            guard_armed <= 0;
            forced_test_q <= 0;
            start_used_q <= 0;
            drive_request_q <= 0;
        end else begin
            if (stop_done) begin
                guard_armed <= 0;
                start_used_q <= 0;
                drive_request_q <= 0;
            end else if (guarded_start && !reject_cmd) begin
                start_used_q <= 1;
                drive_request_q <= drive_start;
            end else if (guard_write && wd==32'd1 && guard_eligible &&
                         !test_stat[0] && !start_used_q) guard_armed <= 1;
            if (inject_error) forced_test_q <= 1;
        end
    end
    // Match the actual guard operands, including error sources which can
    // veto an otherwise plausible ADC code. No-frame events never promote
    // the preceding sample to a trigger frame. SEQ is the completed-frame
    // count on this edge, not a later firmware poll (modulo 65536).
    wire [7:0] trace_sources = {control_expired,inject_error,
        (!rst_bus_link_ni || !link_up_i),sync_error,trace_stale,trace_rail,adc_err,trace_over};
    wire trace_other = !adc_cal || !adc_ready || start_zero;
    wire [8:0] trace_mask = {trace_other,trace_sources};
    wire [15:0] trace_seq = adc_seq + {15'd0,adc_frame};
    // U/V/W are equal for all firmware drive commits. Capture the last
    // acknowledged U request, never the software shadow or an in-flight
    // update. On a concurrent ACK, PEND=1 describes the pre-edge state.
    reg [16:0] trace_ccr_q;
    reg trace_ccr_valid_q;
    always @(posedge clk_bus_i or negedge rst_bus_ni) begin
        if (!rst_bus_ni) begin
            trace_ccr_q <= 0;
            trace_ccr_valid_q <= 0;
        end else if (!rst_bus_link_ni || !link_up_i) begin
            trace_ccr_valid_q <= 0;
        end else if (cfg_done_i && cfg_result_i==0) begin
            trace_ccr_q <= cfg_data_o[29:13];
            trace_ccr_valid_q <= 1;
        end
    end
    wire [31:0] trace_meta = {trace_seq,1'b1,adc_frame,adc_cal,drive_request_q,
        cfg_busy,trace_ccr_valid_q,drive_sync_i,trace_mask};
    wire [121:0] trace_data = {adc_trip_o,trace_ccr_q,
        zw,(adc_frame ? aw : 12'd0),zv,(adc_frame ? av : 12'd0),
        zu,(adc_frame ? au : 12'd0),trace_meta};
    // One-cycle observation pipeline. adc_trip_o is itself registered:
    // its first asserted cycle selects exactly the packet that caused it.
    // Max is independent of ADC_LIMIT's interval ACK. It includes the
    // triggering conversion and excludes every subsequent sample. Ties
    // keep the first frame. Invalid events may still arrive AFTER a trip.
    reg [121:0] trace_pipe_q;
    reg [11:0] trace_mag_q, trace_best_q;
    reg trace_sample_q, trace_invalid_q, trace_armed_q;
    // Align SCK3 context with the registered ADC packet, not with the
    // subsequent UART read. Post-trigger samples do not feed back into TRIP.
    reg [47:0] hist_context_q;
    always @(posedge clk_bus_i) hist_context_q <= capture_i;
    wire [127:0] hist_packet = {
        trace_sample_q,trace_pipe_q[13],trace_pipe_q[9],
        trace_pipe_q[10] && !(|trace_pipe_q[120:115]),trace_pipe_q[11],
        trace_pipe_q[12],trace_pipe_q[121],trace_pipe_q[14],trace_pipe_q[8:0],
        trace_pipe_q[114:104],trace_pipe_q[31:16],
        trace_pipe_q[91:80],trace_pipe_q[67:56],trace_pipe_q[43:32],
        (trace_pipe_q[14] ? hist_context_q : 48'b0)};
    bldc_history u_history (
        .clk_i(clk_bus_i), .rst_ni(rst_bus_ni),
        .arm_i(guard_armed && !trace_armed_q),
        .end_i(!guard_armed && trace_armed_q),
        .first_trip_i(adc_trip_o && !trace_trip_q[15]),
        .crossed_i(trace_sample_q && trace_pipe_q[12] && trace_mag_q >= 12'd400),
        .zero_i({zw,zv,zu}), .packet_i(hist_packet),
        .select_i(wr && addr==12'h0d0), .index_i(wd[5:0]),
        .header_a_o(hist_a), .header_b_o(hist_b),
        .z0_o(hist_z0), .z1_o(hist_z1), .row_o(hist_row)
    );
    always @(posedge clk_bus_i or negedge rst_bus_ni) begin
        if (!rst_bus_ni) begin
            trace_pipe_q <= 0;
            trace_mag_q <= 0;
            trace_sample_q <= 0;
            trace_invalid_q <= 0;
            trace_armed_q <= 0;
            trace_best_q <= 0;
            trace_trip_q <= 0;
            trace_bad_q <= 0;
            trace_max_q <= 0;
        end else begin
            trace_pipe_q <= trace_data;
            trace_mag_q <= trace_mag;
            trace_armed_q <= guard_armed;
            trace_sample_q <= guard_armed && !adc_trip_o && adc_frame && adc_cal &&
                              !(|trace_mask[8:1]);
            trace_invalid_q <= (guard_armed || adc_trip_o) && adc_cal && (|trace_mask[8:1]);
            if (adc_trip_o && !trace_trip_q[15]) trace_trip_q <= trace_pipe_q;
            if (trace_invalid_q && !trace_bad_q[15]) trace_bad_q <= trace_pipe_q;
            if (guard_armed && !trace_armed_q) begin
                trace_best_q <= 0;
                trace_max_q <= 0;
            end else if (trace_sample_q && (!trace_max_q[15] || trace_mag_q > trace_best_q)) begin
                trace_best_q <= trace_mag_q;
                trace_max_q <= trace_pipe_q;
            end
        end
    end

    wire [7:0] set_bits = {reject_stop,reject_snap,reject_cmd,reject_cfg,
                           stop_done,snap_done_i,cmd_done_i,cfg_done_i};
    wire [7:0] clr_bits = wr && addr==FLAGS ? wd[7:0] : 8'd0;
    always @(posedge clk_bus_i or negedge rst_bus_link_ni) begin
        if (!rst_bus_link_ni) begin
            rate_k<=0; u<=0; v<=0; w<=0; mode<=0; hall_cfg<=0; argument<=0;
            cfg_data_o<=0; cmd_arg_o<=0; cmd_opcode_o<=0;
            cfg_valid_o<=0; cmd_valid_o<=0; snap_valid_o<=0; stop_req_o<=0;
            cfg_busy<=0; cmd_busy<=0; snap_busy<=0; stopping<=0;
            snap_ok<=0; applied_ok<=0; initial_profile_q<=0; flags<=0;
            accept_seq<=0; done_seq<=0; applied_seq<=0; cfg_result<=0; cmd_result<=0;
        end else begin
            flags <= (flags & ~clr_bits) | set_bits;
            if (wr) case (addr)
                RATE:     rate_k <= merged[12:0];
                CCR_U:    u <= merged[16:0];
                CCR_V:    v <= merged[16:0];
                CCR_W:    w <= merged[16:0];
                MODE:     mode <= merged[18:0] & 19'h70fff;
                HALL_CFG: hall_cfg <= merged[23:0];
                ARG:      argument <= merged;
                default: ;
            endcase
            if (cfg_valid_o && cfg_ready_i) cfg_valid_o<=0;
            if (cmd_valid_o && cmd_ready_i) cmd_valid_o<=0;
            if (snap_valid_o && snap_ready_i) snap_valid_o<=0;
            if (commit && !reject_cfg) begin
                // Freeze profile validity on exactly the same edge as the
                // payload. guard_idle also requires completion of this CFG.
                initial_profile_q <= drive_profile && u == 17'd120 && v == 17'd120 && w == 17'd120;
                cfg_data_o <= {hall_cfg[23:16],mode[18],hall_cfg[15:0],
                               mode[17:16],mode[11:0],w,v,u,rate_k};
                accept_seq<=accept_seq+1'b1; cfg_busy<=1; cfg_valid_o<=1;
            end
            if (command && !reject_cmd) begin
                // Validate all 32 ARG bits before narrowing. The readable
                // shadow remains intact, even if the operation is invalid.
                cmd_opcode_o <= guarded_start ? CMD_START : checked_opcode(wd[2:0], argument);
                cmd_arg_o <= guarded_start ? {24'b0,drive_start} : argument[24:0];
                cmd_busy <= 1;
                cmd_valid_o <= 1;
            end
            if (request && !reject_snap) begin
                snap_valid_o<=1; snap_busy<=1; snap_ok<=0;
            end
            if (stop && !reject_stop) begin stopping<=1; stop_req_o<=1; end
            if (stop_req_o && stop_ack_i && !cfg_busy && !cmd_busy) stop_req_o<=0;
            if (stop_done) stopping<=0;
            if (cfg_done_i) begin
                cfg_busy<=0; cfg_result<=cfg_result_i; done_seq<=accept_seq;
                if (cfg_result_i==0) begin applied_seq<=accept_seq; applied_ok<=1; end
            end
            if (cmd_done_i) begin cmd_busy<=0; cmd_result<=cmd_result_i; end
            if (snap_done_i) begin snap_busy<=0; snap_ok<=1; end
        end
    end
endmodule

// Sys20 digital test. A frame here is a synthetic conversion result;
// ADC serial timing and all physical inputs remain on the original path.
module bldc_adc_selftest (
    input  wire clk_i, rst_ni, pad_locked_i, start_i, clear_i,
    output wire [31:0] status_o
);
    localparam [2:0] IDLE=0, PRIME=1, ZERO=2, CAL=3,
                     SAMPLE=4, CHECK=5, ACK=6, DONE=7;
    reg [2:0] state_q, step_q;
    reg [5:0] count_q;
    reg [11:0] actions_q;
    reg error_q, guard_rst_n_q;
    wire done = state_q == DONE;
    wire busy = state_q != IDLE && !done;
    // Keep providing quiet samples after completion so the guard's
    // watchdog cannot manufacture a late trip or invalidate the result.
    wire sample_valid = state_q == PRIME || state_q == CAL ||
                        state_q == SAMPLE || (done && (&count_q));
    wire zero_start = state_q == ZERO;
    wire ack = state_q == ACK;
    // This is private to the duplicate guard. pad_locked_i never changes.
    wire locked = state_q < SAMPLE;
    wire [11:0] raw_u = state_q == SAMPLE && step_q == 0 ? 12'd2207 :
                        state_q == SAMPLE && step_q == 4 ? 12'd1448 : 12'd2048;
    wire [11:0] raw_v = state_q == SAMPLE && step_q == 1 ? 12'd1888 : 12'd2048;
    wire [11:0] raw_w = state_q == SAMPLE && step_q == 2 ? 12'd2288 : 12'd2048;
    wire [11:0] peak, zu, zv, zw;
    wire [1:0] level;
    wire trip, ready, calibrated, zero_busy, bad;
    bldc_adc_guard #(.HOLD_COUNTS(160), .REDUCE_COUNTS(240), .TRIP_COUNTS(600)) u_guard (
        .clk_i(clk_i), .rst_ni(guard_rst_n_q), .valid_i(sample_valid), .error_i(1'b0),
        .raw_u_i(raw_u), .raw_v_i(raw_v), .raw_w_i(raw_w), .zero_i(zero_start),
        .locked_i(locked), .ack_i(ack), .zero_u_o(zu), .zero_v_o(zv), .zero_w_o(zw),
        .peak_o(peak), .level_o(level), .ready_o(ready), .busy_o(zero_busy),
        .calibrated_o(calibrated), .bad_o(bad), .trip_o(trip), .seq_o(), .clean_o(), .trace_magnitude_o(),
        .trace_over_o(), .trace_rail_o(), .trace_stale_o()
    );
    // The report stores observed decisions in chronological order, least
    // significant pair first. The reference values feed only error_q.
    assign status_o = {12'hb16, actions_q, 1'b0, pad_locked_i, ready,
                       calibrated, trip, error_q, done, busy};
    reg [11:0] expected_peak;
    reg [1:0] expected_level;
    always @* begin
        case (step_q)
            0: begin expected_peak=159;  expected_level=0; end
            1: begin expected_peak=160;  expected_level=1; end
            2: begin expected_peak=240;  expected_level=2; end
            3: begin expected_peak=0;   expected_level=0; end
            4: begin expected_peak=600; expected_level=3; end
            default: begin expected_peak=0; expected_level=3; end
        endcase
    end
    // Drive private async reset only from a flop, never the ICB decoder.
    // CLEAR also aborts an in-progress test. PRIME runs on the first clock
    // following release, providing a good frame before ZERO.
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) guard_rst_n_q <= 0;
        else if (clear_i) guard_rst_n_q <= 0;
        else if (start_i && state_q == IDLE) guard_rst_n_q <= 1;
    end
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            state_q <= IDLE;
            step_q <= 0;
            count_q <= 0;
            actions_q <= 0;
            error_q <= 0;
        end else if (clear_i) begin
            state_q <= IDLE;
            step_q <= 0;
            count_q <= 0;
            actions_q <= 0;
            error_q <= 0;
        end else begin
            case (state_q)
                IDLE: if (start_i) state_q <= PRIME;
                PRIME: state_q <= ZERO;
                ZERO: state_q <= CAL;
                CAL: begin
                    if (!ready || !zero_busy || bad || trip || calibrated) error_q <= 1;
                    count_q <= count_q + 1'b1;
                    if (&count_q) state_q <= SAMPLE;
                end
                SAMPLE: begin
                    if (!ready || !calibrated || zero_busy || bad || peak != 0 ||
                        trip != (step_q == 5) || zu != 2048 || zv != 2048 || zw != 2048)
                        error_q <= 1;
                    state_q <= CHECK;
                end
                CHECK: begin
                    if (!ready || !calibrated || zero_busy || bad ||
                        trip != (step_q >= 4) || peak != expected_peak || level != expected_level)
                        error_q <= 1;
                    actions_q[2*step_q +: 2] <= level;
                    state_q <= ACK;
                end
                ACK: begin
                    if (step_q == 5) state_q <= DONE;
                    else begin
                        state_q <= SAMPLE;
                        step_q <= step_q + 1'b1;
                    end
                end
                DONE: count_q <= count_q + 1'b1;
                default: begin state_q <= DONE; error_q <= 1; end
            endcase
        end
    end
endmodule

// ADC observer only. Both banks see the same pipelined sys20 bundle.
// A retains the first driven sample reaching the former 400-count boundary.
// B retains the first hardware trip, or disarm if there was no hardware trip.
// No history signal controls the guard, PWM permission or fault latching.
module bldc_history (
    input wire clk_i, rst_ni, arm_i, end_i, first_trip_i, crossed_i,
    input wire [35:0] zero_i,
    input wire [127:0] packet_i,
    input wire select_i,
    input wire [5:0] index_i,
    output wire [31:0] header_a_o, header_b_o, z0_o, z1_o,
    output wire [127:0] row_o
);
    reg [35:0] zero_q;
    reg [5:0] read_q;
    reg bank_q;
    wire [127:0] data_a, data_b;
    wire [30:0] hdr_a, hdr_b;
    wire busy_a, busy_b;
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            zero_q <= 0;
            read_q <= 0;
            bank_q <= 0;
        end else begin
            if (arm_i) zero_q <= zero_i;
            if (select_i) read_q <= index_i;
            bank_q <= read_q[5];
        end
    end
    assign z0_o = {8'b0,zero_q[23:0]};
    assign z1_o = {20'b0,zero_q[35:24]};
    assign header_a_o = {busy_a || busy_b,hdr_a};
    assign header_b_o = {busy_a || busy_b,hdr_b};
    assign row_o = bank_q ? data_b : data_a;
    bldc_history_bank u_a (
        .clk_i(clk_i), .rst_ni(rst_ni), .start_i(arm_i), .mark_i(crossed_i),
        .close_i(end_i || first_trip_i), .packet_i(packet_i),
        .read_i(read_q[4:0]), .header_o(hdr_a), .busy_o(busy_a), .data_o(data_a));
    bldc_history_bank u_b (
        .clk_i(clk_i), .rst_ni(rst_ni), .start_i(arm_i), .mark_i(first_trip_i || end_i),
        .close_i(1'b0), .packet_i(packet_i),
        .read_i(read_q[4:0]), .header_o(hdr_b), .busy_o(busy_b), .data_o(data_b));
endmodule

module bldc_history_bank (
    input wire clk_i, rst_ni, start_i, mark_i, close_i,
    input wire [127:0] packet_i,
    input wire [4:0] read_i,
    output wire [30:0] header_o,
    output wire busy_o,
    output wire [127:0] data_o
);
    reg [127:0] mem [0:31];
    reg [127:0] data_q;
    reg visible_q;
    reg active_q, hit_q, truncated_q;
    reg [5:0] count_q;
    reg [4:0] next_q, hit_index_q;
    reg [3:0] tail_q;
    reg [12:0] wait_q;
    wire frame = packet_i[120];
    // Do not duplicate the last conversion on a frameless trip or disarm.
    // A synthetic row with FRAME=0 and zero RAW preserves event ordering.
    wire trigger_now = !hit_q && mark_i;
    wire push = active_q && !start_i && (frame || trigger_now);
    // Keep the RAM itself free of reset logic. Only selected rows inside
    // the current acquisition are visible, even after a short capture.
    always @(posedge clk_i) begin
        if (push) mem[next_q] <= packet_i;
        data_q <= mem[read_i];
        visible_q <= {1'b0,read_i} < count_q;
    end
    assign data_o = visible_q ? data_q : 128'b0;
    assign busy_o = active_q;
    assign header_o = {hit_q,count_q,next_q,hit_index_q,truncated_q,13'b0};
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            active_q <= 0;
            hit_q <= 0;
            truncated_q <= 0;
            count_q <= 0;
            next_q <= 0;
            hit_index_q <= 0;
            tail_q <= 0;
            wait_q <= 0;
        end else if (start_i) begin
            active_q <= 1;
            hit_q <= 0;
            truncated_q <= 0;
            count_q <= 0;
            next_q <= 0;
            hit_index_q <= 0;
            tail_q <= 0;
            wait_q <= 0;
        end else if (active_q) begin
            if (push) begin
                next_q <= next_q + 1'b1;
                if (!count_q[5]) count_q <= count_q + 1'b1;
            end
            if (trigger_now) begin
                hit_q <= 1;
                hit_index_q <= next_q;
                tail_q <= 8;
            end else if (hit_q) begin
                // 409.6 us at sys20 bounds the wait even if ADC stops.
                if (frame && tail_q == 1) active_q <= 0;
                else if (&wait_q) begin
                    truncated_q <= 1;
                    active_q <= 0;
                end
                if (frame) tail_q <= tail_q - 1'b1;
                wait_q <= wait_q + 1'b1;
            end else if (close_i) active_q <= 0;
        end
    end
endmodule

`default_nettype wire
