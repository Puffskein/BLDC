// Output-pin oracle. No testbench force on requests, trip or reset logic.
`timescale 1ns/1ps
`default_nettype none
`define HOST dut.u_soc.e203_soc_ins
`define PLL dut.u_soc.clk_unit.pll
module tb_pwm_pads;
    localparam integer DT_W=12;
    `include "bldc_defs.svh"
    reg clk50=0, run50=1, rst=1, s2=0;
    reg [2:0] hall=3'b001;
    always #10 if (run50) clk50=~clk50;
    wire [2:0] h,l;
    wire tx,cs,sck;
    wire [5:0] pads={h,l};
    reg ext_drive=0;
    reg [5:0] ext=0;
    assign h=ext_drive ? ext[5:3] : 3'bzzz;
    assign l=ext_drive ? ext[2:0] : 3'bzzz;
`ifdef CHECK_DRIVE
    localparam integer ON=1;
    e203_primer25k_pwm_top #(.MOTOR_OUTPUT_ENABLE(1)) dut (
`else
    localparam integer ON=0;
    // Deliberately leave the parameter unspecified to test the shipped default.
    e203_primer25k_pwm_top dut (
`endif
        .clk50(clk50),.reset_btn(rst),.break_btn(s2),.uart_rx(1'b1),.uart_tx(tx),
        .hall_pad_i(hall),.hin_pad(h),.lin_pad(l),.adc_din_i(3'b0),
        .adc_nsel_o(cs),.adc_sck_o(sck)
    );
    wire m=dut.u_soc.clk_motor_i;
    wire safe_n=dut.u_soc.safe_async_ni;
    wire [5:0] req={dut.hi_on,dut.lo_on};
    wire [5:0] inactive=ON ? 6'b0 : 6'bzzzzzz;
    reg monitor=0, must_stay_off=0;
    integer cycles=0, frames=0, gaps=0, pin_periods=0;
    reg [5:0] seen=0;
    always @(h or l) begin
        if (monitor && !ON && !ext_drive && {h,l}!==6'bzzzzzz)
            $fatal(1,"unexpected bridge driver");
        if (monitor && ON && (|(h&l))) $fatal(1,"simultaneous H and L");
        if (must_stay_off && {h,l}!==inactive) $fatal(1,"automatic restart/glitch");
    end
    always @(negedge m) if (monitor) begin
        #0.01; // Allow continuous pad assignments to settle after a TB vector change.
        if (dut.pad_oe!==ON[0] || {cs,sck}!==2'b10) $fatal(1,"OE/ADC mismatch");
        if (ON && ((^pads)===1'bx || pads!==req)) $fatal(1,"mapping or unknown drive");
        if (!ON && pads!==(ext_drive ? ext : 6'bzzzzzz)) $fatal(1,"high Z failure");
    end
    task automatic check_off;
        begin
            if (pads!==inactive || req!==0) $fatal(1,"not off %b %b at %t",pads,req,$time);
        end
    endtask
    task automatic boot_wait;
        begin
            wait(safe_n===1);
            repeat(10) @(negedge m);
            check_off();
            if (`HOST.cmd_r!==1) $fatal(1,"core not ready");
        end
    endtask
    task automatic command(input [2:0] op,input [31:0] arg,input [3:0] result);
        begin
            @(negedge m);
            if (`HOST.cmd_r!==1) $fatal(1,"cmd ready");
            `HOST.op=op; `HOST.arg=arg; `HOST.cmd_v=1;
            @(negedge m);
            `HOST.cmd_v=0;
            if (`HOST.cmd_done!==1 || `HOST.cmd_rc!==result)
                $fatal(1,"cmd=%d result=%d expected=%d",op,`HOST.cmd_rc,result);
        end
    endtask
    task automatic configure(input integer k,mode,dead,input bit sync);
        integer n;
        reg [16:0] cu,cv,cw;
        begin
            n=(mode==2)?k:2*k;
            cu=n/5; cv=2*n/5; cw=4*n/5;
            @(negedge m);
            if (`HOST.cfg_r!==1) $fatal(1,"cfg ready");
            `HOST.cfg={8'h7e,sync,16'd3,mode[1:0],dead[11:0],cw,cv,cu,k[12:0]};
            `HOST.cfg_v=1;
            @(negedge m); `HOST.cfg_v=0;
            wait(`HOST.cfg_done===1);
            if (`HOST.cfg_rc!==RES_OK) $fatal(1,"configuration rejected rc=%d",`HOST.cfg_rc);
            repeat(12) @(negedge m);
        end
    endtask
    task automatic phase(input integer source,sink);
        reg [5:0] action;
        reg [18:0] stamp;
        begin
            action=0;
            action[source*2+:2]=2'b01;
            action[sink*2+:2]=2'b11;
            @(negedge m);
            if (`HOST.snap_r!==1) $fatal(1,"snap ready");
            `HOST.snap_v=1;
            @(negedge m); `HOST.snap_v=0;
            if (`HOST.snap_done!==1 || `HOST.snapshot[20:16]!=={2'b11,hall})
                $fatal(1,"invalid Hall snapshot");
            stamp={`HOST.snapshot[15:0],`HOST.snapshot[18:16]};
            command(CMD_SET_PHASE,{7'b0,stamp,action},RES_OK);
        end
    endtask
    task automatic stop_core;
        begin
            @(negedge m); `HOST.stop=1;
            @(negedge m);
            if (`HOST.stop_ack!==1) $fatal(1,"no stop ack");
            check_off(); `HOST.stop=0;
        end
    endtask
    task automatic start_core(input integer k,mode,dead,source,sink,input bit sync);
        begin
            configure(k,mode,dead,sync);
            phase(source,sink);
            check_off();
            must_stay_off=0;
            command(CMD_START,0,RES_OK);
        end
    endtask

    // Selected CCR fractions 1/5,2/5,4/5 have integral slot boundaries
    // for each tested K. Derive the oracle from elapsed time only.
    task automatic waveform(input integer k,mode,dead,source,sink,input bit sync);
        integer t, offset, width, slot, a, edges, last_fall, last_side, gap_count;
        reg [2:0] eh,el;
        reg [5:0] sample;
        reg ph,pl;
        time last_rise, last_tick;
        begin
            width=source==0?2000:source==1?4000:8000;
            offset=mode==0?0:mode==1?10000-width:10000-width/2;
            start_core(k,mode,dead,source,sink,sync);
            ph=0; pl=0; edges=0; last_rise=0; last_fall=-1; last_side=0;
            gap_count=0; last_tick=$time;
            for (t=0;t<30000;t=t+1) begin
                @(negedge m);
                if ($time-last_tick!=10) $fatal(1,"motor clock is not 100 MHz");
                last_tick=$time;
                sample=ON?pads:req;
                seen=seen|sample;
                if ((^sample)===1'bx || |(sample[5:3]&sample[2:0])) $fatal(1,"illegal levels");
                slot=t%10000;
                a=(slot+10000-offset)%10000;
                eh=0; el=0;
                if(t>=dead) begin
                    el[sink]=1;
                    eh[source]=(a>=dead && a<width);
                    el[source]=sync && a>=width+dead;
                end
                if(sample!=={eh,el})
                    $fatal(1,"waveform K=%d align=%d t=%d got=%b expected=%b",k,mode,t,sample,{eh,el});
                // Measure rising-edge period and both switch-over intervals.
                if (ph && !sample[3+source]) begin last_fall=t; last_side=1; end
                if (pl && !sample[source]) begin last_fall=t; last_side=2; end
                if (!ph && sample[3+source]) begin
                    if(last_rise!=0 && !(mode==2 && edges==1)) begin
                        if($time-last_rise!=100000) $fatal(1,"period not 100 us");
                        pin_periods=pin_periods+1;
                    end
                    last_rise=$time; edges=edges+1;
                    if (last_side==2) begin
                        if(t-last_fall!=dead) $fatal(1,"L to H deadtime");
                        gap_count=gap_count+1;
                    end
                end
                if (!pl && sample[source] && last_side==1) begin
                    if(t-last_fall!=dead) $fatal(1,"H to L deadtime");
                    gap_count=gap_count+1;
                end
                ph=sample[source+3]; pl=sample[source];
            end
            if (edges<3 || (sync && gap_count<5) || (!sync && gap_count!=0))
                $fatal(1,"edge coverage");
            cycles=cycles+30000; frames=frames+3; gaps=gaps+gap_count;
            $display("WAVE pwm=%0d sink=%0d K=%0d align=%0d high_ticks=%0d DT=%0d sync=%0d",source,sink,k,mode,width-dead,dead,sync);
            stop_core();
        end
    endtask
    task automatic trip_test(input integer kind);
        time lost_at;
        begin
            // Enter a genuine active U+ / V- interval before each fault.
            start_core(5000,0,50,0,1,1'b1);
            repeat(90) @(negedge m);
            if(req!==6'b001010 || (ON && pads!==6'b001010)) $fatal(1,"inactive precondition");
            // Halt all three clock sources without advancing another motor edge.
            run50=0;
            force `PLL.motor_oscillator=0;
            force `PLL.oscillator=0;
            #1.2;
            case(kind)
                0: s2=1;
                1: rst=1;
                2: `PLL.inhibit_lock=1;
            endcase
            #0.1;
            check_off();
            if (kind!=0 && safe_n!==0) $fatal(1,"qualified lock did not drop");
            must_stay_off=1;
            #1;
            if (kind==0) begin
                s2=0; #0.5; s2=1; #0.5; s2=0; // short pulses with clock stopped
            end
            #39;
            check_off();
            run50=1;
            release `PLL.oscillator;
            release `PLL.motor_oscillator;
            if(kind==0) begin
                repeat(12) @(negedge m);
                command(CMD_START,0,RES_FAULT_ACTIVE);
                command(CMD_CLEAR_FAULT,1,RES_OK);
                command(CMD_START,0,RES_STALE_PHASE);
            end else begin
                repeat(5) @(negedge m);
                check_off();
                lost_at=$time;
                rst=0; `PLL.inhibit_lock=0;
                boot_wait();
                if($time-lost_at<2000000) $fatal(1,"lock interval shortened");
                command(CMD_START,0,RES_FAULT_ACTIVE);
                command(CMD_CLEAR_FAULT,1,RES_OK);
                command(CMD_START,0,RES_NOT_READY);
            end
            repeat(10010) @(negedge m);
            check_off();
            $display("TRIP kind=%0d stopped clocks, no restart, explicit re-arm required",kind);
        end
    endtask
    integer i,j,mode,rate,d;
    initial begin
        if ($test$plusargs("TRACE")) begin
            $dumpfile("pads.vcd");
            $dumpvars(0,h,l,s2,rst,safe_n,req,dut.pad_oe,`PLL.LOCK);
        end
        #100;
        check_off(); monitor=1;
        if (!ON) begin
            ext_drive=1;
            for (i=0;i<64;i=i+1) begin
                ext=i[5:0]; #1;
                if(pads!==ext || dut.gpio_in[22:17]!==ext) $fatal(1,"external contention");
            end
            ext_drive=0; #1;
        end
        rst=0; boot_wait();
        command(CMD_CLEAR_FAULT,1,RES_OK);
        for(mode=0; mode<3; mode=mode+1)
            for(j=0;j<3;j=j+1) begin
                rate=(j==0)?2500:(j==1)?3750:5000;
                d=(j==0)?3:(j==1)?50:100;
                for(i=0;i<3;i=i+1)
                    waveform(rate,mode,d,i,(i+1+(j%2))%3,1'b1);
            end
        waveform(5000,0,50,0,2,1'b0);
        if(seen!==6'b111111 || pin_periods<56) $fatal(1,"not all signals toggled");
        trip_test(0);
        trip_test(1);
        trip_test(2);
        // After relock a new configuration, fresh sector and START must work.
        start_core(5000,0,50,0,1,1'b1);
        repeat(90) @(negedge m);
        if(req!==6'b001010 || (ON && pads!==req)) $fatal(1,"restart failed");
        stop_core();
        $display("PASS PWM PADS enable=%0d cycles=%0d frames=%0d measured_periods=%0d dead_gaps=%0d",
                 ON,cycles,frames,pin_periods,gaps);
        $finish;
    end
    initial #25000000 $fatal(1,"timeout");
endmodule
`undef HOST
`undef PLL
`default_nettype wire
