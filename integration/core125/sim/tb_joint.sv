`timescale 1ns/1ps
`default_nettype none
// Black-box stimuli at the motor port. White-box probes check timer cadence
// against floor(i*K/5000), independently of the hardware accumulator.
module tb_joint;
    localparam integer DT_W=12;
    `include "bldc_defs.svh"
    reg clk=0, rst=1, safe=1, brk=0, stop=0;
    reg [2:0] hall=1, op=0;
    reg [31:0] arg=0;
    reg cfg=0, cmd=0, snap=0;
    reg [102:0] packet=0;
    wire [81:0] status;
    wire [3:0] rc, reply;
    wire [2:0] hi,lo;
    wire cr,cd,mr,md,sr,sd,ack,irq;
    always #5 clk=~clk;
    bldc_core #(.MIN_DEAD_TICKS(3),.TIMEOUT_TICKS(60000)) dut(
        .clk_motor_i(clk),.rst_motor_ni(rst),.safe_async_ni(safe),
        .hall_async_i(hall),.break_async_i(brk),
        .cfg_valid_i(cfg),.cfg_ready_o(cr),.cfg_data_i(packet),
        .cfg_done_o(cd),.cfg_result_o(rc),
        .cmd_valid_i(cmd),.cmd_ready_o(mr),.cmd_opcode_i(op),.cmd_arg_i(arg),
        .cmd_done_o(md),.cmd_result_o(reply),
        .stop_req_i(stop),.stop_ack_o(ack),
        .snap_valid_i(snap),.snap_ready_o(sr),.snap_data_o(status),.snap_done_o(sd),
        .irq_motor_o(irq),.hi_on_o(hi),.lo_on_o(lo));
    integer cycle=0, frames=0, sectors=0;
    reg [81:0] last_status=0;
    always @(posedge clk) begin
        cycle=cycle+1;
        #2;
        if ((^{hi,lo})===1'bx || |(hi & lo)) $fatal(1,"illegal gates %d",cycle);
        if (rst && safe && !sd && status!==last_status) $fatal(1,"live snapshot");
        last_status=status;
        if (dut.period_evt) frames=frames+1;
        if ((!dut.phase_valid_q || !dut.running || dut.fault_q!=0) && {hi,lo}!==0)
            $fatal(1,"gate permission");
    end
    task automatic tick;
        begin @(posedge clk); #1; end
    endtask
    task automatic send(input [2:0] code,input [31:0] payload,input [3:0] expected);
        begin
            while(!mr) tick();
            cmd=1; op=code; arg=payload; tick(); cmd=0;
            if (md!==1 || reply!==expected)
                $fatal(1,"op=%d arg=%h rc=%d expected=%d t=%d",code,payload,reply,expected,cycle);
        end
    endtask
    task automatic capture;
        begin
            while(!sr) tick();
            snap=1; tick(); snap=0;
            if (!sd || status[31:28]!==0 || status[47:39]!==0 || (^status)===1'bx)
                $fatal(1,"SNAP format");
        end
    endtask
    task automatic commit(input integer k,input integer align,input integer duty,
                          input integer filt,input integer sync,input [3:0] expected);
        begin
            while(!cr) tick();
            packet={8'h7e,sync[0],filt[15:0],align[1:0],12'd3,
                    duty[16:0],duty[16:0],duty[16:0],k[12:0]};
            cfg=1; tick(); cfg=0;
            while(!cd) tick();
            if(rc!==expected) $fatal(1,"config rc %d expected %d",rc,expected);
        end
    endtask
    task automatic halt;
        begin
            stop=1; tick();
            if (!ack || {hi,lo}!==0 || dut.running) $fatal(1,"STOP");
            stop=0; tick();
            if (ack) $fatal(1,"recycle STOP");
        end
    endtask
    task automatic select_phase(input [5:0] action,input [3:0] expected);
        send(CMD_SET_PHASE,{7'd0,status[15:0],status[18:16],action},expected);
    endtask
    // One full sector per fixture step. These codes are synthetic, not a
    // measured motor wiring table. No commutation lookup resides in the RTL.
    function automatic [5:0] action(input integer sector);
        case (sector)
            0: action=6'b00_11_01;
            1: action=6'b11_00_01;
            2: action=6'b11_01_00;
            3: action=6'b00_01_11;
            4: action=6'b01_00_11;
            default: action=6'b01_11_00;
        endcase
    endfunction
    function automatic [2:0] hcode(input integer sector);
        case (sector)
            0: hcode=1; 1: hcode=3; 2: hcode=2;
            3: hcode=6; 4: hcode=4; default: hcode=5;
        endcase
    endfunction
    task automatic gates(input integer sector);
        reg [2:0] src,ret;
        begin
            src=1<<(sector/2);
            ret=1<<(((sector+1)/2+1)%3);
            repeat(3) begin tick(); if ({hi,lo}!==0) $fatal(1,"short dead time"); end
            tick();
            if (hi!==src || lo!==ret) $fatal(1,"sector %d gates %b %b",sector,hi,lo);
            sectors=sectors+1;
        end
    endtask
    task automatic frame(input integer k,input integer align,input integer percent);
        integer i,steps,limit,duty,ctr,raw,prev,age;
        reg [2:0] eh,el;
        begin
            limit=(align==2)?k:2*k;
            duty=(limit*percent)/100;
            commit(k,align,duty,4,1,RES_OK);
            repeat(10) tick();
            capture();
            if (status[20:16]!==5'b11001) $fatal(1,"Hall baseline");
            select_phase(action(0),RES_OK);
            send(CMD_START,0,RES_OK);
            prev=-1; age=0;
            for (i=0;i<10000;i=i+1) begin
                steps=i*k/5000;
                ctr=align==0 ? steps : align==1 ? 2*k-1-steps :
                    (steps<k ? steps : 2*k-steps);
                raw=(align==2 && steps>=k) ? ctr<=duty : ctr<duty;
                #1;
                if (dut.u_pwm.count_o!==ctr[15:0] || dut.u_pwm.pwm_raw_o!=={3{raw[0]}})
                    $fatal(1,"reference mismatch K=%d align=%d i=%d",k,align,i);
                age=(raw==prev)?age+1:0;
                prev=raw;
                eh=(age>=3 && raw)?1:0;
                el=((age>=3 && !raw)?1:0) | ((i>=3)?2:0);
                tick();
                if ({hi,lo}!=={eh,el} || dut.period_evt!==(i==9999))
                    $fatal(1,"frame K=%d mode=%d duty=%d i=%d got %b %b",k,align,duty,i,hi,lo);
            end
            // Real frame event and simultaneous clear must leave bit 0 set.
            send(CMD_CLEAR_IRQ,1,RES_OK);
            if (!irq || !dut.pending_q[0]) $fatal(1,"period IRQ lost");
            send(CMD_CLEAR_IRQ,1,RES_OK);
            if (irq || dut.pending_q[0]) $fatal(1,"period clear");
            halt();
        end
    endtask
    integer i,j,mark,edge0,origin;
    reg [15:0] seq0;
    initial begin
        if ($test$plusargs("dump")) begin
            $dumpfile("joint.vcd");
            $dumpvars(0,clk,hall,cmd,op,arg,md,reply,hi,lo,status,irq,stop,brk,
                dut.hall_update,dut.hall,dut.seq,dut.speed_valid,dut.ticks,
                dut.phase_valid_q,dut.pending_q,dut.fault_q,dut.running);
        end
        #1; rst=0; repeat(3) tick(); rst=1; repeat(8) tick();
        send(CMD_CLEAR_FAULT,1,RES_OK);
        send(CMD_SET_IRQ_MASK,7'h7f,RES_OK);
        commit(5000,0,10000,4,0,RES_OK);
        repeat(10) tick(); capture();
        if(status[20:0]!=={2'b11,3'd1,16'd1} || !status[33] || !irq) $fatal(1,"init Hall");
        send(CMD_CLEAR_IRQ,2,RES_OK);
        select_phase(action(0),RES_OK);
        send(CMD_START,0,RES_OK); origin=cycle;
        gates(0);
        // N=4, three spurious samples must not alter an active phase.
        hall=7; repeat(3) tick(); hall=1; repeat(8) tick();
        if (dut.seq!=1 || {hi,lo}!==6'b001010 || irq) $fatal(1,"glitch");
        commit(5000,0,10000,5,0,RES_BAD_STATE);
        if(dut.u_hall.filter_ticks_q!==4) $fatal(1,"live filter change");
        mark=cycle;
        for(i=1;i<=6;i=i+1) begin
            while (cycle<mark+i*120) tick();
            hall=hcode(i%6);
            repeat(5) begin tick(); if(!dut.phase_valid_q) $fatal(1,"early Hall"); end
            // Old snapshot W1C on the confirmation edge.
            send(CMD_CLEAR_IRQ,2,RES_OK);
            if(dut.phase_valid_q || {hi,lo}!==0 || dut.seq!==i+1 || !dut.running)
                $fatal(1,"missed phase revocation");
            tick();
            if(!irq) $fatal(1,"missing Hall IRQ");
            send(CMD_CLEAR_IRQ,2,RES_OK);
            if (!irq) $fatal(1,"old snapshot cleared newer edge");
            select_phase(action(i%6),RES_STALE_PHASE);
            capture();
            if(status[18:16]!==hcode(i%6) || status[15:0]!==i+1 || !status[33] ||
               status[22:21]!==2'b01 || status[81:80]!==((i==1)?0:1) ||
               status[79:48]!==((i==1)?0:120)) $fatal(1,"torn observation %h",status);
            send(CMD_CLEAR_IRQ,66,RES_OK);
            if(irq) $fatal(1,"fresh clear");
            select_phase(action(i%6),RES_OK);
            gates(i%6);
        end
        $display("PASS six-step handoff: 6 changes, 120 ticks/edge, 4-sample filter, atomic snapshots");
        if ($test$plusargs("dump")) $dumpoff;
        // The wait for the next sector must not stretch the PWM frame.
        packet={8'h7e,1'b0,16'd4,2'd0,12'd3,17'd5000,17'd5000,17'd5000,13'd2500};
        if (!cr) $fatal(1,"config not ready");
        cfg=1; tick(); cfg=0;
        while(cycle-origin<9874) begin
            tick(); if (dut.period_evt || cd) $fatal(1,"early update");
        end
        // Confirm changes at E9880, E10000 and E10120. A 2:1 rate change,
        // a period and a Hall update coincide. Timestamps must stay at 10 ns.
        for(j=1;j<=3;j=j+1) begin
            while(cycle-origin<9754+j*120) tick();
            hall=hcode(j); repeat(6) tick();
            if (dut.phase_valid_q || {hi,lo}!==0 || dut.period_evt!==(j==2))
                $fatal(1,"Hall/period alignment");
            if (dut.u_pwm.rate_q!==((j<2)?5000:2500)) $fatal(1,"active K");
            tick();
            if (cd!==(j==2) || (cd && rc!=0)) $fatal(1,"lost config completion");
            capture();
            if(status[18:16]!==hcode(j) || !status[33] || status[32]!==(j==2) ||
               (j>=2 && (status[79:48]!==120 || status[81:80]!==1)))
                $fatal(1,"speed or causes changed on rate switch: %h",status);
            send(CMD_CLEAR_IRQ,127,RES_OK); select_phase(action(j),RES_OK);
            gates(j);
        end
        $display("PASS K=5000->2500 + Hall + period: speed=120 motor clocks across switch");
        halt();
        hall=hcode(0); repeat(10) tick(); capture();
        if(status[18:16]!==1) $fatal(1,"fixture back to sector zero");
        send(CMD_CLEAR_IRQ,127,RES_OK);
        send(CMD_SET_IRQ_MASK,1,RES_OK);
        for (j=0;j<3;j=j+1) begin
            frame(2500,j,0); frame(3333,j,37); frame(3750,j,50); frame(5000,j,100);
        end
        $display("PASS waveform: 12 frames x 10000 clocks, K=2500/3333/3750/5000, 3 alignments");
        // Reconfiguration flushes position and speed. Repeating identical
        // settings must leave sequence and timing history intact.
        commit(3750,0,2500,0,0,RES_OK);
        repeat(7) tick(); capture();
        if (status[81:48]!==0 || !status[20]) $fatal(1,"rearm");
        seq0=status[15:0]; send(CMD_CLEAR_IRQ,127,RES_OK);
        send(CMD_SET_IRQ_MASK,2,RES_OK);
        // Force a real full 16-bit wrap without touching any DUT register.
        for(i=0;i<65536;i=i+1) begin hall=(i%2)?1:3; tick(); end
        repeat(5) tick();
        send(CMD_CLEAR_IRQ,2,RES_OK);
        if (dut.seq!==seq0 || !irq) $fatal(1,"unseen sequence wrap");
        capture();
        if(status[79:48]!==1 || status[81:80]!==1 || !status[33])
            $fatal(1,"full-rate capture");
        send(CMD_CLEAR_IRQ,2,RES_OK);
        if (irq) $fatal(1,"wrap re-ack");
        commit(3750,0,2500,0,0,RES_OK); repeat(4) tick(); capture();
        if (status[15:0]!==seq0 || status[79:48]!==1) $fatal(1,"identical reconfig");
        repeat(60000) tick(); capture();
        if (status[81:48]!=={2'b10,32'd0}) $fatal(1,"speed timeout");
        $display("PASS Hall sequence wrap, identical commit and speed timeout while PWM stopped");
        // Real default 100 us phase timeout. Additional changes cannot extend it.
        select_phase(action(0),RES_OK); send(CMD_START,0,RES_OK);
        hall=3; repeat(3) tick(); edge0=cycle;
        if(dut.phase_valid_q || !dut.running) $fatal(1,"phase wait");
        repeat(100) tick(); hall=2;
        while(cycle-edge0<9999) begin
            tick(); if(!dut.running || {hi,lo}!==0) $fatal(1,"deadline moved");
        end
        tick(); if(dut.running || dut.fault_q!==2 || {hi,lo}!==0) $fatal(1,"deadline");
        repeat(3) tick(); capture();
        if(!status[35] || !status[25] || !status[23]) $fatal(1,"timeout reporting");
        send(CMD_CLEAR_IRQ,127,RES_OK);
        if (!dut.fault_q[1]) $fatal(1,"IRQ cleared fault");
        send(CMD_CLEAR_FAULT,2,RES_OK);
        send(CMD_START,0,RES_STALE_PHASE);
        if (frames!=14 || sectors!=10) $fatal(1,"coverage frames=%d sectors=%d",frames,sectors);
        $display("PASS joint: 100 MHz frames=%0d sectors=%0d cycles=%0d",frames,sectors,cycle);
        $finish;
    end
    initial begin #4000000; $fatal(1,"joint watchdog"); end
endmodule
`default_nettype wire
