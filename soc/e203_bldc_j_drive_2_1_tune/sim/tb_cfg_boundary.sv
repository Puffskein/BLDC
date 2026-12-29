`timescale 1ns/1ps
`default_nettype none
// Exercise an already-pending configuration on the actual last PWM slot.
// All stimuli use core inputs. Hierarchical probes are observation only.
module tb_cfg_boundary;
    localparam integer DT_W = 12;
    `include "bldc_defs.svh"
    localparam integer GRACE = 8, LAST = 9999;
    localparam integer NORMAL = 0, LEGAL = 1, INVALID = 2, STOP = 3,
                       DEADLINE = 4, SW = 5, STOP_INVALID = 6, BEFORE_DEADLINE = 7;
    reg clk = 0, rst_n = 0, stop = 0, cfg = 0, cmd = 0;
    reg [2:0] hall = 2, op = 0;
    reg [31:0] arg = 0;
    reg [CFG_10K_W-1:0] payload = 0;
    wire cfg_ready, cfg_done, cmd_ready, cmd_done, stop_ack;
    wire [3:0] cfg_result, cmd_result;
    wire [2:0] hi, lo;
    always #5 clk = !clk;
    bldc_core #(.DT_W(DT_W), .MIN_DEAD_TICKS(100), .PHASE_TIMEOUT_TICKS(GRACE)) dut (
        .clk_motor_i(clk), .rst_motor_ni(rst_n), .safe_async_ni(1'b1),
        .hall_async_i(hall), .break_async_i(1'b0),
        .cfg_valid_i(cfg), .cfg_ready_o(cfg_ready), .cfg_data_i(payload),
        .cfg_done_o(cfg_done), .cfg_result_o(cfg_result),
        .cmd_valid_i(cmd), .cmd_ready_o(cmd_ready), .cmd_opcode_i(op), .cmd_arg_i(arg),
        .cmd_done_o(cmd_done), .cmd_result_o(cmd_result),
        .stop_req_i(stop), .stop_ack_o(stop_ack),
        .snap_valid_i(1'b0), .snap_ready_o(), .snap_done_o(), .snap_data_o(),
        .irq_motor_o(), .hi_on_o(hi), .lo_on_o(lo)
    );

    task automatic command(input [2:0] opcode, input [31:0] data);
        begin
            @(negedge clk);
            if (cmd_ready !== 1) $fatal(1,"command not ready");
            op = opcode; arg = data; cmd = 1;
            @(posedge clk); #1; cmd = 0;
            if (cmd_done !== 1 || cmd_result !== RES_OK)
                $fatal(1,"command %0d result %0d",opcode,cmd_result);
        end
    endtask

    task automatic submit(input [12:0] rate, input [16:0] ccr);
        begin
            @(negedge clk);
            if (cfg_ready !== 1) $fatal(1,"configuration not ready");
            payload = {8'h7e,1'b0,16'd1,2'b00,12'd100,ccr,ccr,ccr,rate};
            cfg = 1;
            @(posedge clk); #1; cfg = 0;
            if (cfg_done !== 0 || cfg_ready !== 0) $fatal(1,"configuration handshake");
        end
    endtask

    task automatic check_bank(input bit updated);
        reg [16:0] ccr;
        begin
            ccr = updated ? 17'd420 : 17'd120;
            if (dut.u_pwm.rate_q !== (updated ? 13'd3750 : 13'd5000) ||
                dut.u_pwm.arr_q !== (updated ? 16'd7499 : 16'd9999) ||
                dut.u_pwm.compare.ccr_u_q !== ccr || dut.u_pwm.compare.ccr_v_q !== ccr ||
                dut.u_pwm.compare.ccr_w_q !== ccr)
                $fatal(1,"unexpected PWM bank at %0t updated=%b",$time,updated);
        end
    endtask

    task automatic trial(input integer mode);
        integer n;
        reg commit, stopping, bad_hall, new_hall;
        reg [3:0] expected_fault;
        begin
            commit = mode == NORMAL || mode == LEGAL || mode == BEFORE_DEADLINE;
            stopping = mode == STOP || mode == STOP_INVALID;
            bad_hall = mode == INVALID || mode == STOP_INVALID;
            new_hall = bad_hall || mode == LEGAL;
            expected_fault = (mode == INVALID || mode == DEADLINE) ? 4'b0010 :
                             mode == SW ? 4'b0100 : 4'b0000;
            @(negedge clk); rst_n = 0; hall = 2;
            repeat (3) @(negedge clk);
            rst_n = 1;
            repeat (8) @(posedge clk);
            command(CMD_CLEAR_FAULT, 15);
            submit(5000, 120);
            wait (cfg_done === 1); #1;
            if (cfg_result !== RES_OK) $fatal(1,"initial configuration");
            repeat (10) @(posedge clk);
            command(CMD_SET_PHASE, {7'b0,dut.seq,3'd2,6'h0d});
            repeat (1) @(posedge clk);
            command(CMD_START, 0);
            if (dut.running !== 1 || dut.u_pwm.count_o !== 0) $fatal(1,"start");
            submit(3750, 420);

            // K=5000, left aligned, one count per clock. A raw Hall change
            // crosses two synchronizer edges before the publishing edge.
            for (n=1; n<=LAST; n=n+1) begin
                @(negedge clk);
                if (dut.u_pwm.count_o !== n || dut.running !== 1 ||
                    cfg_done !== 0 || cfg_ready !== 0 || dut.pwm_applied !== 0)
                    $fatal(1,"mode %0d early transaction at slot %0d",mode,n);
                check_bank(0);
                if ((mode == DEADLINE && n == LAST-GRACE-2) ||
                    (mode == BEFORE_DEADLINE && n == LAST-GRACE-1)) hall = 3;
                if (new_hall && n == LAST-2) hall = bad_hall ? 7 : 3;
            end
            if (dut.u_pwm.frame_end !== 1 || dut.hall_update !== new_hall ||
                dut.valid_after_edge !== !bad_hall)
                $fatal(1,"mode %0d missing boundary stimulus",mode);
            if ((mode == DEADLINE || mode == BEFORE_DEADLINE) &&
                (dut.phase_valid_q !== 0 || dut.remaining_q !== (mode == DEADLINE ? 1 : 2)))
                $fatal(1,"mode %0d wrong grace interval",mode);
            stop = stopping;
            if (mode == SW) begin
                if (cmd_ready !== 1) $fatal(1,"SW fault not ready");
                op = CMD_SW_FAULT; arg = 0; cmd = 1;
            end
            @(posedge clk); #1;
            if (stop_ack !== stopping || dut.fault_q !== expected_fault ||
                dut.pwm_applied !== commit || dut.pwm_rejected !== 0 ||
                dut.u_pwm.count_o !== 0 || dut.u_pwm.biased_q !== (commit ? -14'sd1250 : 14'd0))
                $fatal(1,"mode %0d wrong boundary verdict",mode);
            if (mode == SW && (cmd_done !== 1 || cmd_result !== RES_OK))
                $fatal(1,"SW fault command");
            if (mode != NORMAL && {hi,lo} !== 0) $fatal(1,"mode %0d legs not blank",mode);
            if (cfg_done !== !commit || (!commit && cfg_result !== RES_ABORTED))
                $fatal(1,"mode %0d missing same-edge abort",mode);
            check_bank(commit);
            cmd = 0; stop = 0;
            @(posedge clk); #1;
            if (cfg_done !== commit || (commit && cfg_result !== RES_OK) || dut.pwm_applied !== 0)
                $fatal(1,"mode %0d wrong completion or duplicate write",mode);
            if (mode == BEFORE_DEADLINE && dut.fault_q !== 4'b0010)
                $fatal(1,"grace deadline moved by configuration");
            if (mode == LEGAL && (dut.running !== 1 || dut.fault_q !== 0))
                $fatal(1,"legal Hall edge stopped carrier");
            // Restore legal Hall, stop the carrier and remove the inhibit.
            // A cancelled request must not reappear in the idle write window.
            hall = 2; stop = 1;
            @(posedge clk); #1; stop = 0;
            repeat (6) begin
                @(posedge clk); #1;
                if (cfg_done !== 0 || dut.pwm_applied !== 0) $fatal(1,"late completion");
                check_bank(commit);
            end
            command(CMD_CLEAR_FAULT, 15);
            repeat (5) begin
                @(posedge clk); #1;
                if (cfg_ready !== 1 || cfg_done !== 0 || dut.pwm_applied !== 0 ||
                    dut.fault_q !== 0 || dut.running !== 0 || {hi,lo} !== 0)
                    $fatal(1,"mode %0d stale configuration after clear",mode);
                check_bank(commit);
            end
        end
    endtask

    integer test_id;
    initial begin
        for (test_id=0; test_id<=BEFORE_DEADLINE; test_id=test_id+1) trial(test_id);
        $display("PASS cfg_boundary: 8 final-slot cases, Hall validity, STOP priority, SW fault, grace expiry and no stale apply");
        $finish;
    end
    initial #1200000 $fatal(1,"cfg_boundary timeout");
endmodule
`default_nettype wire
