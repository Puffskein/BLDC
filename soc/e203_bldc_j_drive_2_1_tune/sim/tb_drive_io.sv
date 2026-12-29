`timescale 1ns/1ps
`default_nettype none
// Test-only CPU/PLL substitute. Do not add to Gowin or a full-SoC file list.
// The genuine top, board adapter, BLDC core, Hall filter, PWM and deadtime
// are in this path. Drive accepted motor-domain transactions in lieu of ICB.
// No analog isolators, gate drivers, FETs or configuration-time pads modeled.
module e203_soc_demo(
    input wire [2:0] adc_din_i, output wire adc_nsel_o, adc_sck_o,
    input wire [2:0] hall_async_i,
    input wire break_async_i,
    output wire [2:0] hi_on_o, lo_on_o, output wire drive_permit_o,
    input wire clk_in, tck, tms, tdi, output wire tdo,
    input wire [31:0] gpio_in, output wire [31:0] gpio_out,
    input wire [3:0] qspi_in, output wire [3:0] qspi_out,
    output wire qspi_sck, qspi_cs,
    input wire erstn, dbgmode0_n, dbgmode1_n, dbgmode3_n, bootrom_n, aon_pmu_dwakeup_n,
    output wire aon_pmu_padrst, aon_pmu_vddpaden
);
    assign gpio_out = 32'h00020000;
    reg clk = 0, freeze = 0, safe_n = 1;
    always #5 if (!freeze) clk = ~clk;
    reg cmd = 0, cfg = 0, stop = 0;
    reg [2:0] op = 0;
    reg [31:0] arg = 0;
    reg [102:0] payload = 0;
    wire crdy, cdone, frdy, fdone, ack;
    wire [3:0] cres, fres;
    // Test fixture only. The separate ICB and SoC tests cover authorization.
    // These thresholds are artificial input codes, never current ratings.
    reg sys=0, locked=1, zero=0;
    always #25 sys=~sys;
    wire [11:0] u,v,w,peak;
    wire frame,err,ready,busy,cal,trip;
    wire [1:0] level;
    bldc_ads7866 adc (
        .trigger_i(1'b0), .miss_o(),
        .clk_i(sys),.rst_ni(erstn),.din_i(adc_din_i),.nsel_o(adc_nsel_o),.sck_o(adc_sck_o),
        .valid_o(frame),.error_o(err),.raw_u_o(u),.raw_v_o(v),.raw_w_o(w));
    bldc_adc_guard #(.HOLD_COUNTS(160), .REDUCE_COUNTS(240), .TRIP_COUNTS(600)) guard (
        .clk_i(sys),.rst_ni(erstn),.valid_i(frame),.error_i(err),
        .raw_u_i(u),.raw_v_i(v),.raw_w_i(w),.zero_i(zero),.locked_i(locked),.ack_i(1'b0),
        .ready_o(ready),.busy_o(busy),.calibrated_o(cal),.trip_o(trip),.level_o(level),
        .peak_o(peak),.zero_u_o(),.zero_v_o(),.zero_w_o(),.seq_o(),.bad_o());
    bldc_core #(.DT_W(12), .MIN_DEAD_TICKS(100), .CMD_PRECHECKED(1)) core (
        .drive_mode_o(), .drive_permit_o(drive_permit_o),
        .adc_run_o(), .adc_period_o(),
        .clk_motor_i(clk), .rst_motor_ni(erstn), .safe_async_ni(safe_n),
        .hall_async_i(hall_async_i), .break_async_i(break_async_i | trip),
        .cfg_valid_i(cfg), .cfg_ready_o(frdy), .cfg_data_i(payload),
        .cfg_done_o(fdone), .cfg_result_o(fres),
        .cmd_valid_i(cmd), .cmd_ready_o(crdy), .cmd_opcode_i(op), .cmd_arg_i(arg),
        .cmd_done_o(cdone), .cmd_result_o(cres), .stop_req_i(stop), .stop_ack_o(ack),
        .snap_valid_i(1'b0), .snap_ready_o(), .snap_done_o(), .snap_data_o(),
        .irq_motor_o(), .hi_on_o(hi_on_o), .lo_on_o(lo_on_o)
    );
endmodule

module tb_drive_io;
    localparam integer DT_W = 12;
    `include "bldc_defs.svh"
    localparam integer DT = 100, CLK_NS = 10;
    reg [16:0] ccr = 120;
    reg clk50 = 0, reset = 0, brk = 0;
    reg [2:0] hall = 7;
    wire [2:0] hp, lp;
    wire [2:0] hin=hp, lin=lp; // Measure settled physical top outputs
    wire cs,sck;
    reg [2:0] sdo=0;
    reg [11:0] sample=2048;
    time hold_time;
    always @(negedge cs) begin : model
        integer e;
        reg [11:0] saved;
        sdo=0;
        for (e=1;e<=16;e=e+1) begin
            @(negedge sck or posedge cs);
            if (cs) disable model;
            if (e==3) begin saved=sample; hold_time=$time; end
            if (e>=4 && e<16) sdo <= #120 {{2{e==4}}, saved[15-e]};
        end
    end

    wire [2:0] low_on = lin; // H1L1: both pad groups are active high.
    always #10 clk50 = ~clk50;
    e203_primer25k_top dut (
        .clk50(clk50), .reset_btn(reset), .break_btn(brk), .uart_rx(1'b1), .uart_tx(),
        .hall_pad_i(hall), .hin_pad(hp), .lin_pad(lp), .adc_din_i(sdo),
        .adc_nsel_o(cs), .adc_sck_o(sck)
    );
    wire mclk = dut.u_soc.clk;
    wire [2:0] hi = dut.u_soc.hi_on_o, lo = dut.u_soc.lo_on_o;
    wire [3:0] fault = dut.u_soc.core.fault_q;
    wire [15:0] seq = dut.u_soc.core.seq;
    wire [2:0] code = dut.u_soc.core.hall;
    wire running = dut.u_soc.core.running;
    integer samples = 0, trips = 0;
    reg [2:0] high_seen = 0, low_seen = 0;
    reg forbid = 1;
    // Sample actual top-level pins. Forbid overlap and unknown/high impedance
    // at every request change as well as at settled assertion points.
    always @(hin or lin) if ($time > 2) begin
        if ((^{hin,lin}) === 1'bx || (hin & lin) !== 3'b0)
            $fatal(1, "overlap or X/Z at %0t hin=%b lin=%b", $time, hin, lin);
        if (forbid && {hin,lin} !== 6'b000000)
            $fatal(1, "unexpected re-enable at %0t", $time);
    end
    always @(posedge mclk) begin
        #1;
        if (dut.pad_oe !== (dut.drive_permit && !reset && !brk))
            $fatal(1, "permit mismatch at %0t", $time);
        if ({hp,lp} !== (dut.pad_oe ? {hi,lo} : 6'b0))
            $fatal(1, "unexpected pin state at %0t", $time);
        high_seen = high_seen | hin;
        low_seen = low_seen | low_on;
        samples = samples + 1;
    end

    // Measure every pin reversal, independently of the DUT counter.
    // The stress test uses sync rectification to exercise both directions.
    integer h2l [0:2], l2h [0:2], min_hl [0:2], min_lh [0:2];
    genvar i;
    for (i=0; i<3; i=i+1) begin : g_measure
        time off_h, off_l;
        reg [1:0] last_side = 0;
        initial begin
            h2l[i]=0; l2h[i]=0; min_hl[i]=999999; min_lh[i]=999999;
        end
        always @(negedge hin[i]) off_h = $time;
        always @(negedge lin[i]) off_l = $time;
        always @(posedge hin[i]) if ($time > 2) begin
            if (last_side == 2) begin
                if ($time-off_l < DT*CLK_NS) $fatal(1, "L->H deadtime leg %0d", i);
                if ($time-off_l < min_lh[i]) min_lh[i] = $time-off_l;
                l2h[i] = l2h[i]+1;
            end
            last_side = 1;
        end
        always @(posedge lin[i]) if ($time > 2) begin
            if (last_side == 1) begin
                if ($time-off_h < DT*CLK_NS) $fatal(1, "H->L deadtime leg %0d", i);
                if ($time-off_h < min_hl[i]) min_hl[i] = $time-off_h;
                h2l[i] = h2l[i]+1;
            end
            last_side = 2;
        end
    end

    task automatic pins(input [2:0] h, input [2:0] l);
        if (hin !== h || lin !== l)
            $fatal(1, "at %0t hin=%b lin=%b expected hin=%b lin=%b", $time,hin,lin,h,l);
    endtask
    task automatic idle_cycles(input integer n);
        repeat (n) begin @(posedge mclk); #1; pins(0,0); end
    endtask
    task automatic cmd(input [2:0] opcode, input [31:0] data, input [3:0] expected);
        begin
            @(negedge mclk);
            while (!dut.u_soc.crdy) @(negedge mclk);
            dut.u_soc.op=opcode; dut.u_soc.arg=data; dut.u_soc.cmd=1;
            @(posedge mclk); #1;
            dut.u_soc.cmd=0;
            if (dut.u_soc.cdone !== 1 || dut.u_soc.cres !== expected)
                $fatal(1, "cmd %0d got %0d expected %0d", opcode, dut.u_soc.cres, expected);
        end
    endtask
    task automatic config_pwm(input [11:0] dead, input sync, input [3:0] expected);
        begin
            @(negedge mclk);
            while (!dut.u_soc.frdy) @(negedge mclk);
            dut.u_soc.payload = {8'h7e,sync,16'd4,2'b00,dead,ccr,ccr,ccr,13'd3750};
            dut.u_soc.cfg=1;
            @(posedge mclk); #1; dut.u_soc.cfg=0;
            while (!dut.u_soc.fdone) begin @(posedge mclk); #1; end
            if (dut.u_soc.fres !== expected) $fatal(1, "cfg result %0d", dut.u_soc.fres);
        end
    endtask
    task automatic halt;
        begin
            @(negedge mclk); dut.u_soc.stop=1;
            @(posedge mclk); #1; pins(0,0);
            if (running !== 0 || dut.u_soc.ack !== 1) $fatal(1,"STOP");
            dut.u_soc.stop=0; forbid=1; idle_cycles(3);
        end
    endtask
    task automatic prepare(input [2:0] sector, input [5:0] action, input sync);
        begin
            hall=sector;
            cmd(CMD_CLEAR_FAULT,15,RES_OK);
            config_pwm(DT,sync,RES_OK);
            idle_cycles(12);
            if (code !== sector || fault !== 0) $fatal(1,"sector or fault");
            cmd(CMD_SET_PHASE,{7'b0,seq,sector,action},RES_OK);
            pins(0,0);
            cmd(CMD_START,1,RES_OK);
            if (running !== 1) $fatal(1,"START");
            pins(0,0);
        end
    endtask
    task automatic rise_after_blank(input [2:0] h, input [2:0] l);
        begin
            idle_cycles(DT);
            forbid=0;
            @(posedge mclk); #1; pins(h,l);
        end
    endtask
    task automatic verify_trip(input integer width);
        begin
            // Enter 2 ns after a rising edge. Width 2 ns is wholly between edges.
            #1 brk=1;
            #1 pins(0,0); forbid=1;
            #(width-1) brk=0;
            #1 pins(0,0);
            dut.u_soc.freeze=0;
            idle_cycles(DT+10);
            if (fault[0] !== 1 || running !== 0) $fatal(1,"BREAK not latched");
            cmd(CMD_START,1,RES_FAULT_ACTIVE);
            idle_cycles(4);
            trips=trips+1;
        end
    endtask
    task automatic test_sector(input [2:0] sector, input [5:0] act,
                               input [2:0] h, input [2:0] l);
        begin
            prepare(sector,act,0);
            rise_after_blank(h,l);
            $display("Hall=%b J7 HI[WVU]=%b J7 LO[WVU]=%b",sector,hin,lin);
            verify_trip(2);
        end
    endtask
    // Directed stress on the command interface, not a firmware Hall sequence.
    // Cancel and reverse a pair in the middle of the PWM-ON interval. A
    // SET_PHASE cancels the old legs at E0, then new requests load at E1.
    task automatic reverse_pair(input [2:0] sector, input [5:0] original,
                                input [5:0] swapped, input [2:0] h, input [2:0] l);
        time reversed;
        begin
            prepare(sector,original,0);
            rise_after_blank(h,l);
            cmd(CMD_SET_PHASE,{7'b0,seq,sector,swapped},RES_OK);
            reversed=$time;
            pins(0,0); forbid=1;
            rise_after_blank(l,h);
            if ($time-reversed !== (DT+1)*CLK_NS) $fatal(1,"cancel/reload interval");
            halt();
        end
    endtask

    integer leg;
    time first_on;
    string vcd;
    initial begin
        if ($value$plusargs("VCD=%s",vcd)) begin
            $dumpfile(vcd);
            $dumpvars(1,tb_drive_io);
            $dumpvars(0,dut.u_soc.frame,dut.u_soc.err,dut.u_soc.trip,dut.u_soc.cal,
                dut.u_soc.level,dut.u_soc.peak,dut.u_soc.u,dut.u_soc.v,dut.u_soc.w,
                dut.u_soc.locked,dut.u_soc.zero,dut.u_soc.freeze);
        end
        #1 reset=1; #1 pins(0,0);
        idle_cycles(6);
        reset=0;
        idle_cycles(10);
        cmd(CMD_CLEAR_FAULT,15,RES_OK);
        config_pwm(0,0,RES_LIMIT);
        config_pwm(99,0,RES_LIMIT);
        config_pwm(DT,0,RES_OK);
        idle_cycles(12);
        if (code !== 7 || dut.u_soc.core.code_valid !== 0) $fatal(1,"111 invalid");
        cmd(CMD_START,1,RES_NOT_READY);
        hall=0; idle_cycles(12);
        if (code !== 0 || dut.u_soc.core.code_valid !== 0) $fatal(1,"000 invalid");
        cmd(CMD_START,1,RES_NOT_READY);
        $display("PASS rejected dead=0,99 and START at Hall=111,000");

        // Firmware action table. H and L below are conduction masks, W,V,U.
        test_sector(2,6'h0d,1,2);
        test_sector(3,6'h31,1,4);
        test_sector(1,6'h34,2,4);
        test_sector(5,6'h07,2,1);
        test_sector(4,6'h13,4,1);
        test_sector(6,6'h1c,4,2);

        // Drive profile. K=3750, CCR=120: raw high=160 ticks.
        // With synchronous rectification off, falling edge leaves the PWM leg off.
        prepare(2,6'h0d,0); rise_after_blank(1,2);
        first_on=$time;
        repeat(59) begin @(posedge mclk); #1; pins(1,2); end
        repeat(9940) begin @(posedge mclk); #1; pins(0,2); end
        @(posedge mclk); #1; pins(1,2);
        if ($time-first_on !== 100000) $fatal(1,"period");
        $display("PASS CCR=120 K=3750 synchronous rectification off: pin high pulse=600 ns period=100000 ns");
        halt();

        ccr=375;
        reverse_pair(2,6'h0d,6'h07,1,2);
        reverse_pair(1,6'h34,6'h1c,2,4);
        reverse_pair(4,6'h13,6'h31,4,1);
        for (leg=0;leg<3;leg=leg+1) begin
            if (h2l[leg]<1 || l2h[leg]<1 || min_hl[leg]!=1010 || min_lh[leg]!=1010)
                $fatal(1,"cancel/reload leg %0d",leg);
        end
        $display("PASS sync off CCR=375 all legs H->L and L->H: cancel + deadtime=1010 ns");
        ccr=120;

        // Additional stress only: enable synchronous rectification in this
        // isolated TB to get a direct reversal on each leg in each direction.
        for (leg=0;leg<3;leg=leg+1) begin
            case (leg)
                0: prepare(2,6'h0d,1);
                1: prepare(1,6'h34,1);
                2: prepare(4,6'h13,1);
            endcase
            rise_after_blank(1<<leg,1<<((leg+1)%3));
            repeat(10100) @(posedge mclk);
            #1;
            if (h2l[leg]<1 || l2h[leg]<1 || min_hl[leg]!=1000 || min_lh[leg]!=1000)
                $fatal(1,"reversal coverage leg %0d",leg);
            $display("PASS sync stress leg=%0d H->L min=%0d ns L->H min=%0d ns",
                     leg,min_hl[leg],min_lh[leg]);
            halt();
        end

        // Mid-turnaround BREAK while U is blank and V is still conducting.
        prepare(2,6'h0d,1); rise_after_blank(1,2);
        repeat (110) @(posedge mclk);
        #1 pins(0,2);
        if (dut.u_soc.core.u_pwm.g_bridge[0].dt.remaining_q !== 50)
            $fatal(1,"not inside deadtime");
        verify_trip(65);
        // Freeze the simulated motor clock through a complete BREAK pulse.
        prepare(2,6'h0d,0); rise_after_blank(1,2);
        dut.u_soc.freeze=1; verify_trip(32);
        $display("PASS BREAK: 6 inter-edge pulses, mid-deadtime, halted clock; no automatic restart");

        prepare(2,6'h0d,0); rise_after_blank(1,2);
        #1 reset=1; #1 pins(0,0); forbid=1; #1 reset=0;
        idle_cycles(DT+10);
        cmd(CMD_START,1,RES_FAULT_ACTIVE);
        prepare(2,6'h0d,0); rise_after_blank(1,2);
        #1 dut.u_soc.safe_n=0; #1 pins(0,0); forbid=1; #1 dut.u_soc.safe_n=1;
        idle_cycles(DT+10);
        cmd(CMD_START,1,RES_FAULT_ACTIVE);
        prepare(2,6'h0d,0); rise_after_blank(1,2);
        #1 hall=7;
        repeat (10) @(posedge mclk);
        #1 pins(0,0); forbid=1;
        if (fault[1] !== 1 || running !== 0) $fatal(1,"Hall fault");
        hall=1; idle_cycles(DT+10);
        cmd(CMD_START,1,RES_FAULT_ACTIVE);
        $display("PASS reset, safety input loss, invalid Hall in run; no automatic restart");
        // Exercise a simulated ADC overcurrent on the real core's async
        // BREAK path while motor100 is stopped high. The trip must reach the pins.
        wait(dut.u_soc.ready===1);
        @(negedge dut.u_soc.sys); dut.u_soc.zero=1;
        @(negedge dut.u_soc.sys); dut.u_soc.zero=0;
        wait(dut.u_soc.cal===1);
        @(negedge dut.u_soc.sys); dut.u_soc.locked=0;
        prepare(2,6'h0d,0); rise_after_blank(1,2);
        if (dut.u_soc.trip !== 0 || dut.u_soc.level !== 0) $fatal(1,"spurious guard");
        dut.u_soc.freeze=1;
        sample=2650;
        @(posedge dut.u_soc.trip); #1;
        pins(0,0); forbid=1;
        if (dut.u_soc.peak !== 602 || dut.u_soc.level !== 3 || $time-hold_time!=13551)
            $fatal(1,"wrong peak or ADC response delay %0t",$time-hold_time);
        $display("PASS simulated ADC: HOLD to sticky trip 13550 ns; pins cut with motor clock frozen");
        sample=2048;
        dut.u_soc.freeze=0;
        idle_cycles(2500);
        if (fault[0]!==1 || running!==0 || dut.u_soc.trip!==1) $fatal(1,"ADC trip lost");
        if (trips!=8 || high_seen!==7 || low_seen!==7 || samples<40000)
            $fatal(1,"vacuous coverage");
        $display("PASS J-DRIVE IO (RTL only) samples=%0d BREAK=%0d high=%b low=%b",
                 samples,trips,high_seen,low_seen);
        $finish;
    end
    initial #3000000 $fatal(1, "timeout");
endmodule
`default_nettype wire
