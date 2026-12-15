`timescale 1ns/1ps
`default_nettype none
module tb_main_hall #(parameter integer RUN=1);
    reg b=0, m=0, men=1, rst=0, mrst=0, safe=1, brake=0;
    reg [2:0] hall=1;
    always #27.778 b=~b;
    always #5 if (men) m=~m;
    reg cv=0, rd=1, rr=0;
    reg [31:0] a=0, wd=0;
    reg [3:0] wm=0;
    wire cr, rv, err, irq;
    wire [2:0] hi, lo;
    wire [31:0] data;
    bldc_icb #(.TIMEOUT_TICKS(4000),.SIM_RUN(RUN)) dut (
        .clk_bus_i(b), .rst_bus_ni(rst), .clk_motor_i(m), .rst_motor_ni(mrst),
        .safe_async_ni(safe), .hall_async_i(hall), .break_async_i(brake),
        .icb_cmd_valid_i(cv), .icb_cmd_ready_o(cr), .icb_cmd_addr_i(a),
        .icb_cmd_read_i(rd), .icb_cmd_wdata_i(wd), .icb_cmd_wmask_i(wm),
        .icb_rsp_valid_o(rv), .icb_rsp_ready_i(rr), .icb_rsp_rdata_o(data),
        .icb_rsp_err_o(err), .hi_on_o(hi), .lo_on_o(lo), .irq_o(irq));
    integer n=0, cycles=0;
    reg [31:0] r, state, causes, ticks, speed;
    always @(posedge m) if (rst) begin
        cycles=cycles+1;
        if (|(hi & lo)) $fatal(1,"overlap");
        if (!RUN && {hi,lo}!==0) $fatal(1,"default output interlock");
    end
    task automatic xfer(input bit read_i, input [11:0] off, input [31:0] val,
                        input [3:0] be, input bit bad);
        begin
            @(negedge b);
            a=32'h10040000+off; cv=1; rd=read_i; wd=val; wm=be; rr=0;
            @(posedge b);
            while (!cr) @(posedge b);
            @(negedge b); cv=0;
            if (rv!==1 || err!==bad) $fatal(1,"response %h rv=%b err=%b",a,rv,err);
            r=data;
            if (bad && data!==0) $fatal(1,"bad access returned data");
            if (n%9==0) begin
                repeat (3) @(negedge b);
                if (rv!==1 || cr!==0 || err!==bad || data!==r) $fatal(1,"backpressure");
            end
            rr=1; n=n+1;
            @(negedge b); rr=0;
        end
    endtask
    task automatic wr(input [11:0] off,input [31:0] val);
        xfer(0,off,val,15,0);
    endtask
    task automatic read_reg(input [11:0] off);
        xfer(1,off,0,15,0);
    endtask
    task automatic check_reg(input [11:0] off,input [31:0] val);
        begin
            read_reg(off);
            if (r!==val) $fatal(1,"off=%h got=%h expected=%h",off,r,val);
        end
    endtask
    task automatic finish_op(input [7:0] bit_done);
        integer j;
        begin
            r=0;
            for(j=0;j<200 && !(r&bit_done);j=j+1) read_reg(8);
            if ((r & (bit_done*17))!==bit_done) $fatal(1,"done/reject bit=%h flags=%h",bit_done,r);
        end
    endtask
    task automatic commit_cfg(input [3:0] rc);
        begin
            wr(8,17); wr('h28,1); finish_op(1); read_reg(12);
            if (r[3:0]!==rc) $fatal(1,"cfg rc=%h (expected=%h)",r,rc);
        end
    endtask
    task automatic command(input [2:0] op,input [31:0] arg,input [3:0] rc);
        begin
            wr(8,34); wr('h2c,arg); wr('h30,op); finish_op(2); read_reg(12);
            if (r[7:4]!==rc) $fatal(1,"cmd=%h rc=%h expected=%h",op,r,rc);
        end
    endtask
    task automatic snapshot;
        begin
            wr(8,68); wr('h34,1); finish_op(4); read_reg(4);
            if (!r[5]) $fatal(1,"invalid snapshot");
            read_reg('h44); state=r; read_reg('h48); causes=r;
            read_reg('h4c); ticks=r; read_reg('h50); speed=r;
        end
    endtask
    reg [31:0] old_phase, current_phase;
    initial begin
        if ($test$plusargs("dump")) begin
            $dumpfile("main_hall.vcd");
            $dumpvars(0,hall,brake,hi,lo,irq,dut.u_core.hall,dut.u_core.hall_seq,
                dut.u_core.hall_evt,dut.u_core.ticks,dut.u_core.speed_ok,
                dut.u_core.timeout_flag,dut.u_core.pending,dut.u_core.enable_q,
                dut.u_core.run,dut.u_core.period_evt,dut.u_core.trip,dut.u_core.faults,
                dut.u_core.apply,dut.u_core.stop_req_i,cv,cr,a,rd,wd,rv,rr,data,err);
        end
        #400 rst=1; mrst=1; repeat(10) @(posedge b);
        check_reg(0,32'h424c4401);
        xfer(0,'h11,32'h12345678,15,1);
        xfer(0,'h44,1,15,1);
        xfer(0,'h30,6,15,1);
        xfer(0,'h30,0,0,0);
        xfer(1,'hffc,0,15,1);
        check_reg('h10,0);
        wr('h10,32'h00ff0000); xfer(0,'h10,32'h00000001,1,0);
        check_reg('h10,32'h00ff0001);
        wr('h10,32'h003f0000); wr('h14,32); wr('h20,2); wr('h24,32'h007e0003);
        // Hold motor clock to prove shadow and frozen mailbox are distinct.
        @(negedge m); men=0; wr('h28,1); wr('h10,32'h00010000); wr('h28,1);
        read_reg(8); if (!r[4]) $fatal(1,"busy COMMIT not rejected");
        check_reg('h3c,1); wr(8,16); men=1;
        finish_op(1); check_reg('h3c,32'h10001); check_reg('h40,1);
        if (dut.u_core.active_arr!==63) $fatal(1,"mailbox overwritten");
        commit_cfg(1); check_reg('h40,1); // CCR=32 exceeds ARR+1
        wr('h10,32'h003f0000); commit_cfg(0); check_reg('h40,3);
        snapshot();
        if (state[20:0]!==21'h190001 || causes!==2 || irq!==0) $fatal(1,"initial %h %h",state,causes);
        old_phase={7'd0,state[15:0],state[18:16],6'b00_11_01};
        command(4,16'h7f,0);
        if (irq!==1) $fatal(1,"enabling pending source failed");
        @(negedge m); hall=3; repeat(120) @(negedge m); hall=2;
        repeat(15) @(negedge m);
        check_reg('h44,state); check_reg('h4c,0); // Old frozen snapshot unchanged
        command(2,2,0); // Old sequence cannot erase new Hall event
        if (irq!==1) $fatal(1,"old W1C erased newer Hall update");
        command(1,old_phase,8); snapshot();
        if (state[18:0]!==19'h20003 || (causes&66)!==66 || speed!==1 || ticks!==120)
            $fatal(1,"seq/stale/speed state=%h pending=%h valid=%h ticks=%d",state,causes,speed,ticks);
        current_phase={7'd0,state[15:0],state[18:16],6'b00_11_01};
        command(2,causes,0); if (irq!==0) $fatal(1,"IRQ did not clear");
        command(1,current_phase,0);
        command(0,0,RUN ? 0 : 7);
        if (RUN) begin
            repeat(150) @(negedge m); snapshot();
            if (!causes[0] || !state[21] || !irq) $fatal(1,"period IRQ");
            wr('h20,3); commit_cfg(3); wr('h20,2);
            wait (hi[0] && lo[1]); @(negedge m); men=0;
            #1 brake=1; #1;
            if ({hi,lo}!==0) $fatal(1,"break failed with motor clock stopped");
            #1 brake=0; #100;
            if ({hi,lo}!==0) $fatal(1,"pulse release restarted output");
            men=1; repeat(12) @(negedge m); snapshot();
            if (state[21] || !state[24] || !causes[2]) $fatal(1,"break not latched");
            command(2,causes,0); snapshot();
            if (!state[24] || irq!==0) $fatal(1,"IRQ clear modified fault");
            brake=1; command(3,1,6); brake=0; repeat(10) @(negedge m);
            command(3,1,0); snapshot();
            if (state[24] || state[21] || {hi,lo}!==0) $fatal(1,"fault clear restarted");
        end
        hall=0; repeat(12) @(negedge m); snapshot();
        if (!state[25] || state[20] || !causes[3] || speed!==0) $fatal(1,"invalid Hall");
        hall=1; repeat(12) @(negedge m); command(3,2,0); snapshot();
        if (state[25] || !state[20]) $fatal(1,"valid Hall recovery");
        command(5,0,0); snapshot();
        if (!state[26] || state[27] || !causes[4] || causes[5]) $fatal(1,"software fault bits");
        command(3,4,0); snapshot();
        if (state[26]) $fatal(1,"software fault did not clear");
        // STOP remains asserted across the clock pause. In-flight COMMIT aborts.
        wr(8,'hff); @(negedge m); men=0;
        wr('h28,1); wr('h38,1); wr('h30,0); repeat(4) @(posedge b);
        read_reg(4); if (!r[4] || !r[1]) $fatal(1,"stop did not persist");
        men=1; finish_op(8); read_reg(12);
        if (r[3:0]!==4) $fatal(1,"expected ABORTED cfg result %h",r);
        read_reg(8); if (!r[5]) $fatal(1,"command during STOP was accepted");
        repeat(4050) @(posedge m); snapshot();
        if (speed!==2 || ticks!==0) $fatal(1,"timeout");
        mrst=0; #200; mrst=1; repeat(12) @(posedge b);
        check_reg(4,1); check_reg(8,0); check_reg('h3c,0);
        if (irq!==0) $fatal(1,"stale IRQ after reset");
        $display("PASS: tb_main_hall SIM_RUN=%0d ICB=%0d ticks=120 cases=freeze,stale,irq,break/lock,stop,reset",RUN,n);
        $finish;
    end
    initial begin #600000; $fatal(1,"timeout addr=%h",a); end
endmodule
`default_nettype wire
