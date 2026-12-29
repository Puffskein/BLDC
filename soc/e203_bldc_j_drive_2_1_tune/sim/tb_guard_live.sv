`timescale 1ns/1ps
`default_nettype none
// Board19 O13 peripheral, clocks and serial ADC pins. All normal stimulus
// goes through ICB or the external ports. hi/lo are *internal requests*.
// The board's six physical output mapping and gates are checked in the separate pad test.
module tb_guard_live;
    localparam [11:0] FLAGS='h08, RESULT='h0c, RATE='h10, CCR_U='h14,
         CCR_V='h18, CCR_W='h1c, MODE='h20, HALL_CFG='h24, COMMIT='h28,
         ARG='h2c, CMD='h30, SNAP_REQ='h34, STOP='h38, SNAP0='h44,
         ADC_STAT='h54, ADC_ZERO='h64, ADC_LIMIT='h68, TEST_CTRL='h70,
         GUARD_CTRL='h78, GUARD_STAT='h7c, TUNE='he4;
    localparam [31:0] DEFAULT_PAIR=32'h00f000a0, MAX_PAIR=32'h018f00ef;
    reg b=0, m=0, pause_b=0, rst_n=1, safe_n=1, brk=0;
    reg [2:0] hall=5, din=0;
    reg req=0, rd=1;
    reg [31:0] addr=0, data=0;
    reg [3:0] mask=15;
    wire accept, valid, err, cs, sck, irq;
    wire [31:0] rsp;
    wire [2:0] hi,lo;
    always #25 if(!pause_b) b=~b;
    initial begin #2; forever #5 m=~m; end

    bldc_icb #(.MIN_DEAD_TICKS(100), .SYNC_LINK_SAFETY(1)) dut (
        .clk_bus_i(b), .rst_bus_ni(rst_n), .clk_motor_i(m), .rst_motor_ni(1'b1),
        .safe_async_ni(rst_n && safe_n), .break_async_i(brk), .hall_async_i(hall),
        .icb_cmd_valid_i(req), .icb_cmd_ready_o(accept), .icb_cmd_read_i(rd),
        .icb_cmd_addr_i(addr), .icb_cmd_wdata_i(data), .icb_cmd_wmask_i(mask),
        .icb_rsp_valid_o(valid), .icb_rsp_ready_i(1'b1), .icb_rsp_err_o(err),
        .icb_rsp_rdata_o(rsp), .hi_on_o(hi), .lo_on_o(lo), .irq_o(irq),
        .adc_din_i(din), .adc_nsel_o(cs), .adc_sck_o(sck)
    );

    reg [11:0] u=2040,v=2050,w=2060;
    reg bad_prefix=0;
    integer scenario=0;
    wire link=dut.link_up, synced=dut.adc_synced, frame=dut.adc_frame;
    wire [11:0] raw_u=dut.u_regs.au, raw_v=dut.u_regs.av, raw_w=dut.u_regs.aw;
    wire calibrated=dut.u_regs.adc_cal, frame_err=dut.u_regs.adc_err;
    wire armed=dut.u_regs.guard_armed, eligible=dut.u_regs.guard_eligible;
    wire locked=dut.u_regs.guard_stat[5], injected=dut.u_regs.forced_test_q;
    wire [11:0] peak=dut.u_regs.adc_peak;
    wire [1:0] level=dut.u_regs.adc_level;
    wire consume=dut.u_regs.take_interval, trip=dut.adc_trip;
    wire motor_trip=dut.adc_motor_trip, pwm_trip=dut.u_core.pwm_trip;
    wire period=dut.adc_period, running=dut.u_core.running;
    wire [3:0] fault=dut.u_core.fault_q;
    wire [16:0] ccr=dut.u_core.u_pwm.compare.ccr_v_q;
    wire [2:0] cmd_op=dut.m_cmd_opcode;
    wire cmd_valid=dut.m_cmd_valid;
    wire stop_req=dut.s_stop_req;
    wire [5:0] gates={hi,lo};
    wire break_in=dut.u_core.break_async_i;
    wire permit=dut.drive_permit_o;
    reg driving=0;
    reg hold=0;
    always @(negedge cs) begin : adc
        integer k;
        reg [11:0] su,sv,sw;
        din={2'b0,bad_prefix};
        for(k=1;k<=16;k=k+1) begin
            @(negedge sck or posedge cs);
            if(cs) disable adc;
            if(k==3) begin
                su=u; sv=v; sw=w;
                hold=1; hold <= #50 0;
            end
            if(k>=4 && k<=15) din <= #95 {sw[15-k],sv[15-k],su[15-k]};
            else din <= #95 0;
        end
    end

    task automatic check(input logic ok, input string why);
        if(ok!==1'b1)
            $fatal(1,"case %0d t=%0d ns: %s rsp=%h level=%d peak=%d armed=%b trip=%b fault=%h",
                   scenario,$time,why,rsp,level,peak,armed,trip,fault);
    endtask
    always @(negedge m) if(rst_n && $time>200) begin
        if(!driving) check(locked && !permit,"pad lock status changed");
        if(permit) check(driving && armed && running && !break_in && safe_n,"unqualified permit");
        check((hi&lo)===0,"overlap");
        if(break_in || !armed || !safe_n) check(gates===0,"internal gates escaped");
        if(gates!=0)
            check(running && (!hi || hi==2) && (!lo || lo==1),"wrong H5 sector");
    end
    always @(posedge break_in) if(rst_n) begin
        #1; check(gates===0 && !permit,"BREAK did not cut asynchronously");
    end

    task automatic access(input [11:0] off,input read,input [31:0] val,
                          input [3:0] sel,input fail);
        begin
            @(negedge b); req=1; addr=32'h10040000+off; rd=read; data=val; mask=sel;
            @(posedge b); check(accept,"request blocked"); #1; req=0;
            check(valid && err==fail && ((!fail && read) || rsp==0),"ICB response");
        end
    endtask
    task automatic wr(input [11:0] off,input [31:0] val);
        access(off,0,val,15,0);
    endtask
    task automatic read_reg(input [11:0] off);
        access(off,1,0,15,0);
    endtask
    task automatic wait_flag(input integer bitnum);
        begin
            read_reg(FLAGS);
            while(!rsp[bitnum] && !rsp[bitnum+4]) read_reg(FLAGS);
            check(rsp[bitnum] && !rsp[bitnum+4],"mailbox rejection");
        end
    endtask
    task automatic command(input [2:0] op,input [31:0] arg,input [3:0] expected);
        begin
            wr(FLAGS,'h22); wr(ARG,arg); wr(CMD,op); wait_flag(1);
            read_reg(RESULT); check(rsp[7:4]==expected,"command result");
        end
    endtask
    task automatic reject_drive;
        begin
            wr(FLAGS,'h22); wr(GUARD_CTRL,4);
            read_reg(FLAGS); check((rsp & 'h22)=='h20 && !dut.s_cmd_valid,"unsafe drive accepted");
        end
    endtask
    task automatic reject_bank;
        begin
            wr(FLAGS,'h11); wr(COMMIT,1);
            read_reg(FLAGS); check((rsp & 'h11)=='h10 && !dut.s_cfg_valid && ccr==120,"unsafe bank accepted");
        end
    endtask
    task automatic denied;
        begin
            wr(FLAGS,'h22); wr(GUARD_CTRL,2);
            read_reg(FLAGS); check((rsp & 'h22)=='h20 && !dut.s_cmd_valid,"dry start accepted");
            reject_drive();
        end
    endtask
    task automatic stop;
        begin
            wr(FLAGS,'h88); wr(STOP,1);
            check(armed,"disarmed before STOP completion");
            wait_flag(3);
            check(!armed && !running && !permit && gates==0 && locked,"STOP completion");
        end
    endtask
    task automatic init;
        begin
            rst_n=0; u=2040; v=2050; w=2060; brk=0; bad_prefix=0;
            repeat(5) @(negedge b); rst_n=1;
            wait(link && synced && dut.u_regs.adc_ready);
            read_reg(GUARD_STAT);
            check(rsp==32'ha2100038,"reset guard status");
            wr(GUARD_CTRL,1); wr(GUARD_CTRL,3); denied();
            check(!armed && !trip && !injected,"arm before zero");
            wr(ADC_ZERO,1);
            repeat(64) @(posedge frame);
            repeat(3) @(posedge b);
            check(calibrated && !eligible,"fresh post-zero frame required");
            wr(GUARD_CTRL,1); check(!armed,"premature arm");
            @(posedge frame); repeat(3) @(posedge b);
            read_reg(GUARD_STAT); check(rsp==32'ha2100022,"eligible guard status");
        end
    endtask
    task automatic launch;
        reg [31:0] s;
        begin
            wr(GUARD_CTRL,1); read_reg(GUARD_STAT);
            check(rsp==32'ha2100023,"arm");
            wr(ADC_ZERO,1);
            check(calibrated && !dut.u_regs.adc_busy && !trip,"ZERO while armed");
            access(CMD,0,0,15,1);
            command(3,1,0);
            wr(RATE,3750); wr(MODE,100); wr(HALL_CFG,'h7e0004);
            wr(CCR_U,120); wr(CCR_V,120); wr(CCR_W,120);
            wr(FLAGS,'h11); wr(COMMIT,1); wait_flag(0);
            read_reg(RESULT); check(!rsp[3:0],"CFG failed");
            wr(FLAGS,'h44); wr(SNAP_REQ,1); wait_flag(2);
            read_reg(SNAP0); s=rsp;
            check(s[27:19]==9'b000000011 && s[18:16]==5,"initial Hall snapshot");
            command(1,{7'b0,s[15:0],s[18:16],6'h07},0);
            command(2,'h7f,0); command(4,'h7e,0);
            wr(FLAGS,'h22); wr(GUARD_CTRL,driving ? 4 : 2); wait_flag(1);
            read_reg(RESULT); check(!rsp[7:4] && running && ccr==120,"guarded PWM start");
            check(!gates,"first carrier must be blank");
            @(posedge period); wait(hi==2 && lo==1);
            check(running && !trip && !motor_trip,"no active sector");
            check(permit==driving && locked==!driving,"DRYRUN/drive mode mismatch");
            read_reg(ADC_STAT); check(rsp[7]==!driving,"ADC lock status");
            read_reg(GUARD_STAT); check(rsp[5]==!driving,"GUARD lock status");
        end
    endtask
    task automatic check_interval(input [11:0] mag,input [1:0] want,input [1:0] startup);
        begin
            repeat(2) @(posedge frame); repeat(3) @(posedge b);
            read_reg(GUARD_STAT);
            check(rsp[19:8]==mag && rsp[4:3]==want && !trip && running,"peak or level");
            $display("case=%0d t=%0d ns peak=%0d level=%0d running=%b trip=%b",scenario,$time,peak,level,running,trip);
            if(want!=0) denied();
            read_reg(ADC_LIMIT);
            check(rsp=={4'd0,mag,12'd0,startup,want} && peak==0,"interval ACK");
        end
    endtask
    task automatic interval(input [11:0] mag,input [1:0] want);
        check_interval(mag,want,want);
    endtask
    task automatic sticky(input inject);
        begin
            repeat(8) @(posedge b);
            check(armed && trip && pwm_trip && fault[0] && irq && !running && gates==0,
                  "missing live ADC -> BREAK -> IRQ");
            stop();
            wr(TEST_CTRL,0); wr(ADC_ZERO,1); wr(GUARD_CTRL,1);
            denied(); command(3,15,6);
            repeat(2) @(posedge frame); read_reg(GUARD_STAT);
            check(rsp[6:0]=={inject,6'b111100},"sticky trip or test marker");
            read_reg(ADC_LIMIT); check(rsp[3:0]==4'hf,"unsafe ACK");
            access(TUNE,0,DEFAULT_PAIR,15,1);
            check(!running && !armed && trip && !dut.u_regs.adc_busy && gates==0,"unsafe restart");
        end
    endtask

    integer i;
    time sampled;
    initial begin
        #1; scenario=1; init();
        access(GUARD_STAT,0,0,15,1); access(GUARD_CTRL,1,0,15,1);
        access(GUARD_CTRL+1,0,1,15,1);
        for(i=0;i<15;i=i+1) access(GUARD_CTRL,0,1,i[3:0],1);
        access(GUARD_CTRL,0,0,15,1); access(GUARD_CTRL,0,5,15,1);
        for(i=0;i<15;i=i+1) access(GUARD_CTRL,0,4,i[3:0],1);
        access(GUARD_CTRL,0,'h10001,15,1);
        denied();
        // Align GUARD arm with a hot conversion. Returning to midscale
        // must not hide the unconsumed interval peak either.
        @(posedge hold); v=1890; @(posedge hold); @(posedge frame); #1;
        check(peak==0 && level==0 && raw_v==1890 && !eligible,"new hot frame veto");
        wr(GUARD_CTRL,1); check(!armed && level==1 && !trip,"hot arm");
        v=2050; repeat(2) @(posedge frame);
        wr(GUARD_CTRL,1); read_reg(ADC_LIMIT);
        check(!armed && rsp==32'h00a0000f && peak==160,"unarmed ACK / stale peak");
        $display("PASS masks, pre-zero and stale-peak interlocks");

        scenario=2; init();
        $dumpfile("guard_live.vcd");
        $dumpvars(0,scenario,cs,sck,din,hold,frame,raw_u,raw_v,raw_w,frame_err,
                  synced,calibrated,armed,eligible,locked,driving,permit,injected,peak,level,consume,
                  running,period,ccr,hi,lo,trip,motor_trip,break_in,pwm_trip,fault,irq,
                  cmd_op,cmd_valid,stop_req,link,pause_b,brk);
        launch();
        denied(); check(!permit,"DRYRUN promoted");
        u=2199; interval(159,0);
        u=2040; v=1890; interval(160,1);
        v=2050; w=2300; interval(240,2);
        w=2060; interval(0,0);
        @(posedge period); wait(hi==2 && lo==1);
        u=1440; @(posedge hold); sampled=$time;
        @(posedge frame); check(lo==1 && running && !trip,"no active sink before overcurrent");
        @(posedge trip); #1;
        check(peak==600 && level==3 && !injected && gates==0 && $time-sampled==13551,
              "threshold or hold-to-cut latency");
        $display("PASS serial ADC peak=600 -> BREAK t=%0d ns, hold-to-trip=%0d ns, internal gates=0",
                 $time-1,$time-sampled-1);
        u=2040; sticky(0);
        $display("PASS sticky trip through STOP, TESTRESET, ZERO, CLEAR, re-arm and dry start");

        scenario=3; init(); launch();
        // A running COMMIT normally waits for the next wrap. Fault injection
        // must cut immediately and cancel the queued duty update.
        wr(FLAGS,'h11); wr(CCR_V,130); wr(COMMIT,1);
        wait(dut.u_core.cfg_pending_q);
        wr(GUARD_CTRL,3);
        check(trip && injected && gates==0 && !calibrated,"injected error");
        wait_flag(0); read_reg(RESULT);
        check(rsp[3:0]==4 && ccr==120,"pending live CFG not aborted");
        sticky(1); $display("PASS injected fault aborts pending CFG and retains distinct marker");

        scenario=4; driving=1; init(); launch();
        bad_prefix=1; @(posedge frame_err); @(posedge trip);
        bad_prefix=0; sticky(0);
        $display("PASS invalid serial prefix trips while running");

        scenario=5; init(); launch();
        @(negedge b); pause_b=1;
        #40000;
        check(motor_trip && !running && !gates && fault[0] && !trip,"motor-domain watchdog");
        pause_b=0; wait(trip); sticky(0);
        $display("PASS halted sys20 cut by motor100 watchdog and latched after resume");

        scenario=6; init(); launch(); stop();
        check(!trip && !motor_trip,"nominal STOP tripped");
        launch(); #2; brk=1; #1;
        check(gates==0 && !permit,"external BREAK");
        #20; brk=0; repeat(5) @(posedge b);
        check(!trip && !running && fault[0] && pwm_trip && irq,"external BREAK attribution");
        stop(); $display("PASS clean STOP/re-arm and external BREAK preserved");

        scenario=7; init(); launch();
        safe_n=0; #1; check(!link && !gates && !permit,"link loss cut");
        repeat(4) @(posedge b); safe_n=1; wait(link);
        read_reg(GUARD_STAT); check(trip && !eligible && !injected && rsp[2],"link loss trip");
        denied(); stop(); check(trip,"STOP cleared lost-link trip");
        $display("PASS link loss and sticky lock");
        scenario=8; init(); wr(GUARD_CTRL,1);
        reject_drive();
        wr(RATE,3750); wr(MODE,100); wr(HALL_CFG,'h7e0004);
        wr(CCR_U,121); wr(CCR_V,121); wr(CCR_W,121);
        wr(FLAGS,'h11); wr(COMMIT,1); wait_flag(0);
        wr(CCR_U,120); wr(CCR_V,120); wr(CCR_W,120);
        reject_drive(); check(!permit && !running,"shadows overrode wrong bank");
        launch(); denied();
        wr(CCR_V,121); reject_bank();
        wr(CCR_U,1501); wr(CCR_V,1501); wr(CCR_W,1501); reject_bank();
        wr(CCR_U,120); wr(CCR_V,120); wr(CCR_W,120); wr(MODE,101); reject_bank();
        check(permit && armed,"rejection altered mode");
        w=2660; @(posedge trip); #1;
        check(!permit && gates==0 && locked && peak==600,"real drive trip failed");
        w=2060; sticky(0);
        $display("PASS real drive requires applied initial bank, fixed profile, equal capped CCR, single-use grant and sticky cutoff");
        scenario=9; init(); launch(); read_reg(ADC_LIMIT); sampled=$time;
        @(posedge trip); #1;
        check($time-sampled==25000000 && !permit && locked && peak==0,"control-loop watchdog lost");
        sticky(0);
        $display("PASS guard_live: 25 ms controller timeout despite valid ADC, duty inhibited, sticky IRQ");
        scenario=10; init();
        read_reg(TUNE); check(rsp==DEFAULT_PAIR,"TUNE reset");
        wr(TUNE,MAX_PAIR);
        launch();
        access(TUNE,0,DEFAULT_PAIR,15,1);
        read_reg(TUNE); check(rsp==MAX_PAIR,"write while driving");
        u=2206; check_interval(166,1,0);
        u=2278; check_interval(238,1,0);
        u=2279; check_interval(239,1,1);
        u=2280; check_interval(240,2,1);
        u=2438; check_interval(398,2,1);
        u=2439; check_interval(399,2,2);
        u=2501; check_interval(461,2,2);
        u=2639; check_interval(599,2,2);
        u=2640; @(posedge trip); #1;
        check(!permit && gates==0 && locked && peak==600,"tuned hard trip");
        read_reg(ADC_LIMIT); check(rsp==32'h0258000f && peak==600,"TRIP priority");
        u=2040; sticky(0);
        read_reg(TUNE); check(rsp==MAX_PAIR,"TUNE changed after trip");
        $display("PASS TUNE max pair: independent STARTUP/legacy levels, fixed 600 trip");
        scenario=11; init();
        read_reg(TUNE); check(rsp==DEFAULT_PAIR,"reset did not clear custom pair");
        wr(TUNE,32'h00020001);
        wr(GUARD_CTRL,1); check(armed,"arm after tune");
        access(TUNE,0,DEFAULT_PAIR,15,1);
        read_reg(TUNE); check(rsp==32'h00020001,"write while armed");
        driving=0; launch();
        access(TUNE,0,DEFAULT_PAIR,15,1);
        u=2039; check_interval(1,0,1);
        u=2038; check_interval(2,0,2);
        u=2040; check_interval(0,0,0);
        stop(); wr(TUNE,DEFAULT_PAIR);
        read_reg(TUNE); check(rsp==DEFAULT_PAIR,"restore defaults after STOP");
        $display("PASS TUNE min pair: strict limits in DRYRUN and write interlocks");
        $finish;
    end
    initial #60000000 $fatal(1,"timeout in case %0d",scenario);
endmodule
`default_nettype wire
