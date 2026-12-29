`timescale 1ns/1ps
`default_nettype none
// A pending configuration reaches the frame boundary at the same instant
// as the final Hall qualification. Only a confirmed illegal code vetoes it.
module tb_hall_frame;
    `include "master.svh"
    integer start_cycle;
    always @(posedge dut.u_core.running) start_cycle=cycles;
    wire [2:0] sync_word=dut.u_core.u_hall.hall_sync_q;
    wire [2:0] code=dut.u_core.hall;
    wire ok=dut.u_core.valid_after_edge, publish=dut.u_core.hall_update;
    wire frame_end=dut.u_core.u_pwm.frame_end;
    wire cancel_cfg=dut.u_core.cancel_cfg, offer=dut.u_core.offer_cfg;
    wire applied=dut.u_core.pwm_applied, hall_error=dut.u_core.fault_q[1];
    wire [3:0] result=dut.u_core.cfg_result_o;
    wire [12:0] rate=dut.u_core.u_pwm.rate_q;
    wire [5:0] gates={hi,lo};
    wire [15:0] pending=dut.u_core.pending_q;
    wire [15:0] count=dut.u_core.u_pwm.count_o;
    task automatic run_frame(input integer n, input bit invalid, input bit glitch);
        integer target;
        reg [2:0] next_code;
        reg veto;
        begin
            hall=1;
            boot(); command(CLEAR_FAULT,1,0);
            defaults(); wr(HALL_CFG,32'h007e0000|n); commit_cfg(0); start_uv();
            command(CLEAR_IRQ,127,0); command(IRQ_MASK,10,0);
            wr(FLAGS,255); wr(RATE,3750); wr(U,7500); wr(V,4001); wr(W,309);
            wr(COMMIT,1);
            wait(dut.u_core.cfg_pending_q===1);
            target=start_cycle+10000;
            next_code=invalid ? 3'b000 : 3'b101;
            veto=invalid && !glitch;
            // The clock never stops. Two synchronizer ticks precede the
            // first qualified sample. A glitch returns to 001 on sample N.
            while (cycles<target-n-2) @(negedge m);
            if (cycles!=target-n-2 || code!==1 || !offer || !ok)
                $fatal(1,"frame setup");
            hall=next_code;
            repeat(n-1) @(negedge m);
            if (glitch) hall=1;
            @(negedge m);
            if (publish!==0 || cancel_cfg!==0 || offer!==1 || ok!==1)
                $fatal(1,"premature verdict N=%0d",n);
            @(negedge m);
            if (frame_end!==1 || cycles!=target-1 || publish!==!glitch ||
                sync_word!==(glitch?3'd1:next_code) || cancel_cfg!==veto ||
                offer!==!veto || ok!==!veto) $fatal(1,"wrong frame-end decision");
            @(posedge m); #1;
            if (cycles!=target || code!==(glitch?3'd1:next_code) || hall_error!==veto ||
                applied!==!veto || rate!==(veto?5000:3750) || count!==0 ||
                dut.u_core.phase_valid_q!==glitch || (!glitch && gates!==0))
                $fatal(1,"frame-end state mismatch");
            if (veto && result!==4) $fatal(1,"fault did not abort config on F");
            @(posedge m); #1;
            if (pending[1]!==!glitch || pending[3]!==veto)
                $fatal(1,"incorrect Hall/fault events");
            wait_flag(1); read_reg(RESULT);
            if (r[3:0]!==(veto?4'd4:4'd0) || irq!==!glitch) $fatal(1,"CPU verdict");
            check_reg(APPLIED,veto?1:2);
            check_reg(SEQ,32'h0002_0002);
            $display("Hall frame N=%0d invalid=%b glitch=%b F=%0d veto=%b rate=%0d",n,invalid,glitch,target,veto,rate);
        end
    endtask
    initial begin
        if ($test$plusargs("dump")) begin
            $dumpfile("hall_frame.vcd");
            $dumpvars(0,m,hall,sync_word,code,ok,publish,frame_end,cancel_cfg,offer,
                      applied,hall_error,result,rate,gates,pending,count);
        end
        run_frame(4,1,0);
        if ($test$plusargs("dump")) $dumpoff;
        run_frame(4,0,0); run_frame(4,1,1); run_frame(1,1,0); run_frame(1,0,0);
        finish_test();
        $display("PASS Hall frame offset_ps=%0d invalid veto, legal apply, final mismatch, bypass",offset);
        $finish;
    end
endmodule
`default_nettype wire
