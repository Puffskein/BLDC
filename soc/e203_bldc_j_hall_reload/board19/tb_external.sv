`timescale 1ns/1ps
`define MAIN dut.u_soc.e203_soc_ins.u_e203_subsys_top.u_e203_subsys_main
`define P `MAIN.u_e203_subsys_perips
`define B `P.u_bldc
`define C `B.u_core
`define CSR `MAIN.u_e203_cpu_top.u_e203_cpu.u_e203_core.u_e203_exu.u_e203_exu_csr
module tb_external;
    reg clk50=0, reset_btn=1, break_btn=0;
    wire tx;
    reg [2:0] hall_pin=3'b001;
    wire [2:0] hp,lp;
    wire nsel,sck;
`ifdef CHECK_DRIVE
    localparam integer ON=1;
    e203_primer25k_pwm_top #(.MOTOR_OUTPUT_ENABLE(1)) dut(
`else
    localparam integer ON=0;
    e203_primer25k_pwm_top dut(
`endif
        .clk50(clk50),.reset_btn(reset_btn),.break_btn(break_btn),.uart_rx(1'b1),.uart_tx(tx),
        .hall_pad_i(hall_pin),.hin_pad(hp),.lin_pad(lp),.adc_din_i(3'b000),
        .adc_nsel_o(nsel),.adc_sck_o(sck));
    always #10 clk50=~clk50;
    initial begin #2000; reset_btn=0; end
    integer claims=0,completes=0,traps=0,reads=0,writes=0,rsp=0,rtc=0;
    integer frames=0,mcycles=0,prev=0,phases=0,halls=0,latency=0,worst=0;
    integer speed=0,clears=0;
    reg [5:0] seen=0;
    reg pending_claim=0;
    wire bclk=`P.clk;
    wire mclk=dut.u_soc.clk_motor_i;
    wire [2:0] hi=dut.hi_on,lo=dut.lo_on;
    wire [2:0] hall=`C.hall;
    reg s2_seen=0;
    // Each sector is scheduled from the carrier start, independent of
    // GPIO writes and IRQ completion. A 14 ns pulse must not survive N=4.
    integer transitions=0;
    task automatic step(input [2:0] code, input integer delay_ps);
        reg [2:0] old;
        begin
            old=hall_pin;
            #198000;
            hall_pin=0; #14; hall_pin=old;
            #1986;
            if (hall!==old || `C.fault_q!==0) $fatal(1,"short pulse passed");
            #(delay_ps * 0.001);
            hall_pin=code;
            transitions=transitions+1;
        end
    endtask
    initial if (!$test$plusargs("S2") && !$test$plusargs("BAD")) begin
        wait(`C.running===1);
        step(3,1300); step(2,1750); step(6,1900);
        step(4,2250); step(5,2650); step(1,3000);
        #158000;
        if (phases!=7 || seen!==6'h3f || halls!=6 || transitions!=6)
            $fatal(1,"missing external commutation");
        break_btn=1; #0.1;
        if ({hi,lo}!==0 || `C.u_pwm.fast_armed_q!==0 || (ON && {hp,lp}!==0)) $fatal(1,"asynchronous stop failed");
        #500; break_btn=0;
    end
    initial if ($test$plusargs("BAD")) begin
        wait(`C.running===1 && |hi && |lo);
        @(negedge mclk); #0.9; hall_pin=3'b111;
        // Two synchronizer clocks + four equal samples. Only a value
        // sampled at a rising edge counts, never a delta-cycle pulse.
        if (`C.u_hall.filter_ticks_q!==4 || hall!==1 || `C.fault_q!==0)
            $fatal(1,"unexpected illegal-Hall preconditions");
        fork
            begin
                wait(`C.hall_update===1);
                $display("First unsampled change indication t=%0t",$time);
            end
            begin : illegal_edges
                integer edge_no;
                for(edge_no=1;edge_no<=6;edge_no=edge_no+1) begin
                    @(posedge mclk);
                    $display("ILLEGAL edge=%0d t=%0t sync=%b update=%b valid_after_edge=%b",
                        edge_no,$time,`C.u_hall.hall_sync_q,`C.hall_update,`C.valid_after_edge);
                    if (`C.hall_update!==(edge_no==6) || `C.valid_after_edge!==(edge_no!=6))
                        $fatal(1,"wrong Hall decision at edge %0d",edge_no);
                    #0.1;
                    if (edge_no<6 && (hall!==1 || `C.fault_q!==0 || `C.running!==1))
                        $fatal(1,"early trip or publication");
                end
            end
        join
        if (`C.fault_q[1]!==1 || {hi,lo}!==0 || `C.phase_valid_q!==0 || hall!==7 ||
            `C.hall_evt!==1 || `C.running!==0 || (ON && {hp,lp}!==0))
            $fatal(1,"illegal publication fault=%h phase=%b hall=%h pins=%b run=%b",
                   `C.fault_q,`C.phase_valid_q,hall,{hp,lp},`C.running);
        hall_pin=3'b001;
        repeat(100) @(negedge mclk);
        if (!`C.fault_q[1] || {hi,lo}!==0 || `C.running || (ON && {hp,lp}!==0))
            $fatal(1,"illegal Hall auto restart");
        $display("PASS external illegal Hall same-edge trip, latched on recovery");
        $finish;
    end
    always @(posedge mclk) if (`C.running && `C.hall_update) begin
        #0.1;
        if ({hi,lo}!==0 || `C.phase_valid_q || (ON && {hp,lp}!==0))
            $fatal(1,"old phase escaped Hall cancellation");
    end
    // A separate boot exercises S2 while both legs are active and before
    // the self-test writes GPIO3. Stop at PLIC claim, before the firmware
    // would see a deliberately out-of-order event in its scripted sequence.
    initial if ($test$plusargs("S2")) begin
        wait(`C.running===1'b1 && (|hi)===1'b1 && (|lo)===1'b1);
        @(negedge mclk); #1.3;
        if (dut.gpio_out[3]!==0 || dut.u_soc.break_async_i!==0 || claims || !(|hi) || !(|lo))
            $fatal(1,"S2 precondition");
        break_btn=1; #0.1;
        if ({hi,lo}!==0 || dut.u_soc.break_async_i!==1'b1 || `C.u_pwm.fast_armed_q!==0)
            $fatal(1,"H10 did not inhibit immediately");
        s2_seen=1;
        @(posedge mclk); #0.1;
        if (`C.break_sync!==0 || `C.running!==1) $fatal(1,"early status trip");
        @(posedge mclk); #0.1;
        if (`C.break_sync!==1 || `C.running!==0) $fatal(1,"missing two-stage trip");
        #123.3; break_btn=0;
        wait(claims==1); #1;
        if (traps!=1 || `C.pending_q!==16'h0004 || `C.fault_q!==1 ||
            dut.gpio_out[3]!==0 || dut.u_soc.break_async_i!==0 || `C.running!==0 || {hi,lo}!==0)
            $fatal(1,"S2 source/PLIC/fault lost");
        $display("PASS: S2 SoC GPIO3=0 trip=1 no_restart=1 claim=40");
        $finish;
    end
    always @(hi or lo) if (s2_seen && {hi,lo}!==0)
        $fatal(1,"S2 release glitch");
    always @(negedge mclk) begin
        if (dut.pad_oe!==ON[0] || {nsel,sck}!==2'b10) $fatal(1,"pad profile");
        if (!ON && {hp,lp}!==6'bzzzzzz) $fatal(1,"drive in isolated profile");
        if (ON && dut.u_soc.safe_async_ni===1'b1 &&
            ({hp,lp}!=={hi,lo} || (hp & lp)!==0)) $fatal(1,"pad request mismatch");
    end
    function automatic [5:0] action(input [2:0] h);
        case (h)
            1: action=6'h0d;
            3: action=6'h31;
            2: action=6'h34;
            6: action=6'h07;
            4: action=6'h13;
            5: action=6'h1c;
            default:action=0;
        endcase
    endfunction
    always @(posedge dut.u_soc.lfextclk)
        if (!dut.u_soc.reset_n) rtc=rtc+1;
    always @(posedge dut.u_soc.reset_n)
        if (rtc<4) $fatal(1,"short RTC reset");
    always @(posedge bclk) if (`P.rst_n===1'b1) begin
        if (`CSR.cmt_cause_ena) begin
            if (`CSR.cmt_cause!==32'h8000000b) $fatal(1,"trap %h",`CSR.cmt_cause);
            traps=traps+1;
        end
        if (`P.expl_axi_icb_cmd_valid && `P.expl_axi_icb_cmd_ready) begin
            if (`P.expl_axi_icb_cmd_read) reads=reads+1;
            else begin
                writes=writes+1;
                if (`P.expl_axi_icb_cmd_addr[11:0]==12'h030 && `P.expl_axi_icb_cmd_wdata==2) clears=clears+1;
            end
        end
        if (`P.expl_axi_icb_rsp_valid && `P.expl_axi_icb_rsp_ready) begin
            rsp=rsp+1;
            if (`P.expl_axi_icb_rsp_err!==0) $fatal(1,"O13 error");
        end
        if (pending_claim && `MAIN.plic_icb_rsp_valid && `MAIN.plic_icb_rsp_ready) begin
            if (`MAIN.plic_icb_rsp_rdata!==40) $fatal(1,"claim %h",`MAIN.plic_icb_rsp_rdata);
            pending_claim=0; claims=claims+1;
            $display("claim40=%0d hall=%b pending=%h t=%0t",claims,hall,`C.pending_q,$time);
        end
        if (`MAIN.plic_icb_cmd_valid && `MAIN.plic_icb_cmd_ready &&
            `MAIN.plic_icb_cmd_addr[23:0]==24'h200004) begin
            if (`MAIN.plic_icb_cmd_read) pending_claim=1;
            else begin
                if (`MAIN.plic_icb_cmd_wdata!==40 || `B.irq_o!==0) $fatal(1,"bad complete");
                completes=completes+1;
            end
        end
    end
    always @(posedge mclk) if (`C.rst_n===1'b1) begin
        mcycles=mcycles+1;
        if ((hi & lo)!==0) $fatal(1,"overlap or unknown");
        if (`C.period_evt) begin
            if (prev!=0 && mcycles-prev!=10000) $fatal(1,"period %0d",mcycles-prev);
            prev=mcycles;frames=frames+1;
        end
        if (`C.hall_update && `C.running) begin
            halls=halls+1;latency=mcycles;
        end
        if (`C.set_phase) begin
            if (`C.cmd_arg_i[5:0]!==action(hall) || `C.cmd_arg_i[24:6]!=={`C.seq,hall})
                $fatal(1,"phase does not match live Hall");
            phases=phases+1;
            if (latency) begin
                if (mcycles-latency>worst) worst=mcycles-latency;
                if (mcycles-latency>=10000) $fatal(1,"phase timeout");
                latency=0;
            end
        end
        if (`C.running && `C.phase_valid_q && |hi && |lo) begin
            if ({hi,lo} !== {action_high(hall),action_low(hall)}) $fatal(1,"wrong conducting legs hall=%b hi=%b lo=%b",hall,hi,lo);
            seen[hall-1]=1;
        end
        if (`C.snap_take && `C.speed_valid && `C.ticks!=0) speed=speed+1;
        if (!$test$plusargs("BAD") && |`C.fault_q[3:1]) $fatal(1,"unexpected fault %h",`C.fault_q);
    end
    function automatic [2:0] action_high(input [2:0] h);
        case(h) 1,3:action_high=1;2,6:action_high=2;default:action_high=4;endcase
    endfunction
    function automatic [2:0] action_low(input [2:0] h);
        case(h) 1,5:action_low=2;3,2:action_low=4;default:action_low=1;endcase
    endfunction
    always @(posedge dut.u_soc.break_async_i) begin
        #1; if ({hi,lo}!==0) $fatal(1,"Break did not shut off");
    end
    always @(negedge tx)
        if (!reset_btn && dut.u_soc.reset_n !== 1'b1)
            $display("UART transition during SoC reset at %0t reset_n=%b tx=%b",
                     $time,dut.u_soc.reset_n,tx);
    localparam realtime BIT_NS=173.0*1000000000.0/20000000.0;
    string expected="BLDC_OK\015\012";
    integer j,k;
    reg [7:0] c;
    initial begin
        // The vendor PLL model starts its clock after the pushbutton is
        // released. GPIO can still transition from X to reset-low here.
        // Only a falling edge after SoC reset and idle-high starts a byte.
        wait(!reset_btn);
        wait(dut.u_soc.reset_n === 1'b1);
        wait(tx === 1'b1);
        $display("UART decoder armed after SoC reset at %0t",$time);
        for (j=0;j<expected.len();j=j+1) begin
            @(negedge tx); #(BIT_NS/2);
            if (tx!==0) $fatal(1,"UART start");
            for(k=0;k<8;k=k+1) begin #(BIT_NS); c[k]=tx; end
            #(BIT_NS);
            if (tx!==1 || c!==expected[j]) $fatal(1,"UART mismatch %0d got=%h",j,c);
        end
        repeat(500) @(posedge bclk);
        if (traps!=8 || claims!=8 || completes!=8 || clears!=9 || pending_claim ||
            !reads || !writes || reads+writes!=rsp || frames<2 ||
            phases!=7 || halls!=6 || speed<5 || seen!==6'h3f || `C.fault_q!==1 ||
            `C.running!==0 || `B.irq_o!==0 || {hi,lo}!==0 || `MAIN.core_wfi!==1'b1)
            $fatal(1,"end accounting traps=%0d claims=%0d completes=%0d clear=%0d frames=%0d phases=%0d halls=%0d speed=%0d seen=%b",traps,claims,completes,clears,frames,phases,halls,speed,seen);
        $display("PASS external 6 transitions, 6 short pulses rejected, OE=%0d",ON);
        $display("PASS: E203 BLDC CPU UART=BLDC_OK O13=%0d traps=%0d claims=%0d completes=%0d frames=%0d Hall=%0d phases=%0d sectors=%b max_phase_ticks=%0d Break=1 WFI=1",rsp,traps,claims,completes,frames,halls,phases,seen,worst);
        $finish;
    end
    initial begin #8000000; $fatal(1,"CPU timeout: O13=%0d traps=%0d claims=%0d phase=%0d fault=%h",rsp,traps,claims,phases,`C.fault_q); end
endmodule
