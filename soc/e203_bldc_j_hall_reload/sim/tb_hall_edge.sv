`timescale 1ns/1ps
`default_nettype none
// Exercise publication edge E through the real two-clock O13 slave.
// Pause only the test clock at a falling edge to align requests. No DUT force.
module tb_hall_edge;
    `include "master.svh"
    wire [2:0] synced=dut.u_core.u_hall.hall_sync_q, confirmed=dut.u_core.hall;
    wire [2:0] cancel=dut.u_core.cancel_leg;
    wire [15:0] seq=dut.u_core.seq, pending=dut.u_core.pending_q;
    wire [3:0] cmd_result=dut.u_core.cmd_result_o, fault=dut.u_core.fault_q;
    wire update=dut.u_core.hall_update, evt=dut.u_core.hall_evt;
    wire cmd_take=dut.u_core.cmd_take, phase_match=dut.u_core.phase_match;
    wire phase_valid=dut.u_core.phase_valid_q;
    wire [5:0] gates={hi,lo};
    wire [11:0] u_remaining=dut.u_core.u_pwm.g_bridge[0].dt.remaining_q;

    task automatic prepare(input integer n, input integer dead);
        begin
            hall=1; brake=0;
            boot(); command(CLEAR_FAULT,1,0);
            defaults(); wr(HALL_CFG,32'h007e_0000 | n); wr(MODE,dead); commit_cfg(0);
        end
    endtask

    // Input -> E takes two synchronizer clocks plus max(N,1) samples.
    // CMD -> take takes two request clocks, capture, then acceptance.
    task automatic collide(input [2:0] code, input integer n,
                           input [2:0] opcode, input integer lag);
        integer lead;
        begin
            lead=(n<1 ? 1 : n)+2+lag-4;
            wr(FLAGS,255);
            @(negedge m);
            if (lead>=0) begin
                hall=code;
                repeat(lead) @(negedge m);
            end
            men=0; wr(CMD,opcode);
            wait(dut.u_cdc.u_cmd.req_q===1);
            #1; men=1;
            if (lead<0) begin
                repeat(-lead) @(negedge m);
                hall=code;
            end
            @(posedge dut.m_cmd_valid); @(negedge m);
            if (cmd_take!==1 || dut.m_cmd_opcode!==opcode ||
                (lag==0 && update!==1) || (lag==1 && evt!==1))
                $fatal(1,"command alignment failed N=%0d lag=%0d",n,lag);
        end
    endtask

    task automatic finish_command(input [3:0] result);
        begin
            wait_flag(2); read_reg(RESULT);
            if (r[7:4]!==result) $fatal(1,"bus CMD result %h wanted %h",r[7:4],result);
        end
    endtask

    task automatic old_phase(input [2:0] code, input integer n);
        reg [3:0] result;
        begin
            result=(code==0) ? 6 : 8;
            prepare(n,3); start_uv();
            wr(ARG,{7'b0,state[15:0],state[18:16],6'b00_11_01});
            collide(code,n,SET_PHASE,0);
            if (seq!==1 || confirmed!==1 || synced!==code || gates!==6'b001010 ||
                phase_match!==0 || cancel!==7) $fatal(1,"stale phase allowed");
            @(posedge m); #1;
            if (seq!==2 || confirmed!==code || evt!==1 || phase_valid!==0 || gates!==0 ||
                fault!==(code==0 ? 4'h2 : 4'h0) || cmd_result!==result)
                $fatal(1,"incorrect verdict on publication N=%0d Hall=%b",n,code);
            @(posedge m); #1;
            if (evt!==0 || seq!==2 || pending[1]!==1 || (code==0 ? pending[3]!==1 : pending[6]!==1))
                $fatal(1,"lost or repeated edge");
            finish_command(result);
        end
    endtask

    task automatic w1c(input integer lag);
        begin
            prepare(4,3); start_uv(); command(IRQ_MASK,2,0);
            // E: keep the already pending bit from the acknowledged snapshot.
            // E+1: first clear the old bit to prove the new event wins on its own.
            if (lag==1) command(CLEAR_IRQ,2,0);
            wr(ARG,2); collide(5,4,CLEAR_IRQ,lag);
            if (pending[1]!== (lag==0) || dut.u_core.clear_irq[1]!== (lag==1))
                $fatal(1,"wrong W1C guard lag=%0d",lag);
            @(posedge m); #1;
            if (pending[1]!==1 || gates!==0) $fatal(1,"lost Hall event at W1C");
            finish_command(0);
            if (irq!==1) $fatal(1,"Hall IRQ lost at CPU");
            command(CLEAR_IRQ,2,0);
            if (irq!==1) $fatal(1,"unseen Hall event cleared");
            snapshot();
            if (state[18:0]!=={3'd5,16'd2} || causes[1]!==1) $fatal(1,"missing Hall snapshot");
            command(CLEAR_IRQ,2,0);
            if (irq!==0) $fatal(1,"Hall IRQ did not clear after SNAP");
        end
    endtask

    task automatic deadtime_expiry;
        begin
            // Drive target loads at START+1. Five dead ticks expire at START+6.
            prepare(4,5); snapshot();
            command(SET_PHASE,{7'b0,state[15:0],state[18:16],6'b00_11_01},0);
            fork
                command(START,0,0);
                begin
                    @(posedge dut.u_core.running); @(negedge m); hall=5;
                    repeat(5) @(negedge m);
                    if (update!==1 || u_remaining!==1 || gates!==0 || cancel!==7 ||
                        dut.u_core.u_pwm.g_bridge[0].dt.turn_on!==1 ||
                        dut.u_core.u_pwm.g_bridge[0].dt.target_q!==2'b10)
                        $fatal(1,"missed deadtime expiry");
                    @(posedge m); #1;
                    if (dut.u_core.u_pwm.g_bridge[0].dt.target_q!==0 ||
                        dut.u_core.u_pwm.hi_dead!==0 || dut.u_core.u_pwm.lo_dead!==0 ||
                        gates!==0 || phase_valid!==0) $fatal(1,"deadtime revived stale drive");
                end
            join
        end
    endtask

    task automatic break_overlap;
        begin
            prepare(4,3); start_uv();
            @(negedge m); hall=5; repeat(5) @(negedge m);
            if (update!==1 || gates!==6'b001010) $fatal(1,"missed Break alignment");
            #2; brake=1; #1;
            if (gates!==0) $fatal(1,"Break delayed until clock edge");
            #1; brake=0;
            @(posedge m); #1;
            if (gates!==0 || seq!==2 || evt!==1) $fatal(1,"Hall/Break overlap");
            repeat(6) @(negedge m);
            if (gates!==0 || fault[0]!==1 || pending[2:1]!==2'b11)
                $fatal(1,"Break or Hall event lost");
        end
    endtask

    // The snapshot consumes delayed state. E and E+1 must both read the
    // previous complete epoch. At E+2, state, speed and IRQ advance together.
    task automatic sample_snapshot(input integer lag);
        integer first;
        begin
            prepare(4,3); start_uv();
            @(negedge m); first=cycles; hall=5;
            repeat(9) @(negedge m);
            snapshot(); command(CLEAR_IRQ,2,0); wr(FLAGS,255);
            @(negedge m); first=cycles-first; hall=4;
            repeat(3+lag) @(negedge m);
            men=0; wr(SNAP_REQ,1); wait(dut.u_cdc.u_snap.req_q===1);
            #1; men=1;
            @(posedge dut.m_snap_valid); @(negedge m);
            if (dut.u_core.snap_take!==1 || (lag==0 && update!==1) ||
                (lag==1 && evt!==1) || (lag==2 && dut.u_core.speed_valid!==1))
                $fatal(1,"SNAP alignment lag=%0d",lag);
            wait_flag(4);
            read_reg(STATE);state=r; read_reg(CAUSES);causes=r;
            read_reg(TICKS);ticks=r; read_reg(SPEED);speed=r;
            if (lag<2) begin
                if (state[18:0]!=={3'd5,16'd2} || causes[1]!==0 || ticks!==0 || speed!==0)
                    $fatal(1,"torn old SNAP");
            end else if (state[18:0]!=={3'd4,16'd3} || causes[1]!==1 ||
                         ticks!==first || speed!==1) $fatal(1,"torn new SNAP");
        end
    endtask
    initial begin
        if ($test$plusargs("dump")) begin
            $dumpfile("hall_edge.vcd"); $dumpvars(1,tb_hall_edge);
        end
        old_phase(5,4); old_phase(0,4);
        old_phase(5,0); old_phase(5,1); old_phase(5,2);
        w1c(0); w1c(1);
        deadtime_expiry();
        break_overlap();
        sample_snapshot(0); sample_snapshot(1); sample_snapshot(2);
        finish_test();
        $display("PASS Hall edge offset_ps=%0d stale+invalid W1C deadtime Break SNAP(E,E+1,E+2)",offset);
        $finish;
    end
endmodule
`default_nettype wire
