`timescale 1ns/1ps
`define MAIN dut.u_soc.e203_soc_ins.u_e203_subsys_top.u_e203_subsys_main
`define P `MAIN.u_e203_subsys_perips
`define B `P.u_bldc
`define C `B.u_core
`define CSR `MAIN.u_e203_cpu_top.u_e203_cpu.u_e203_core.u_e203_exu.u_e203_exu_csr
module tb_soc_bldc;
    reg clk50=0, reset_btn=1, break_btn=0;
    wire tx;
    e203_primer25k_top dut(.clk50(clk50),.reset_btn(reset_btn),.break_btn(break_btn),.uart_rx(1'b1),.uart_tx(tx));
    always #10 clk50=~clk50;
    initial begin #2000; reset_btn=0; end
    integer claims=0,completes=0,traps=0,reads=0,writes=0,rsp=0,rtc=0;
    integer frames=0,mcycles=0,prev=0,phases=0,halls=0,latency=0,worst=0;
    integer speed=0,clears=0;
    reg [5:0] seen=0;
    reg pending_claim=0;
    wire bclk=`P.clk;
    wire mclk=dut.u_soc.clk_motor_i;
    wire [2:0] hi=dut.hi_req,lo=dut.lo_req;
    wire [2:0] hall=`C.hall;
    // Measure the two distinct events in the ideal RTL fixture. A timing
    // relationship for one possible STA source is not a path delay.
    wire rst_top_n = dut.u_soc.reset_n;
    wire rst_join_n = `B.u_cdc.reset_all_n;
    wire rst_meta_n = `B.u_cdc.u_motor_reset.release_meta_q;
    wire rst_motor_n = `B.rst_m_n;
    reg first_motor_after_top=0, release_checked=0;
    // Trace the two unmodified clocks only around startup to keep the
    // diagnostic VCD small. Outside this window the aliases are X.
    reg reset_trace=0;
    wire rst_sysclk = reset_trace ? dut.u_soc.hfextclk : 1'bx;
    wire rst_mclk = reset_trace ? mclk : 1'bx;
    initial begin
        wait(dut.u_soc.reset_count==12'd2047);
        reset_trace=1;
        wait(release_checked===1);
        repeat(6) @(negedge mclk);
        reset_trace=0;
    end
    realtime t_top, t_first, t_join, t_meta, t_release;
    initial begin
        @(posedge rst_top_n);
        t_top=$realtime;
        if (dut.u_soc.hfextclk!==1'b0) $fatal(1,"expected falling-edge source");
        @(posedge mclk);
        t_first=$realtime;
        if ((t_first-t_top)!=5.0) $fatal(1,"ideal falling-to-rising relation");
        first_motor_after_top=1;
        $display("RESET top=%0.3f ns next_motor=%0.3f ns gap=%0.3f ns (ideal clocks)",t_top,t_first,t_first-t_top);
    end
    initial begin
        @(posedge rst_join_n);
        t_join=$realtime;
        #0.001;
        if ({rst_meta_n,rst_motor_n}!==2'b00) $fatal(1,"early motor release");
        @(posedge mclk); t_meta=$realtime; #0.001;
        if ({rst_meta_n,rst_motor_n}!==2'b10) $fatal(1,"reset stage 1");
        @(posedge mclk); t_release=$realtime; #0.001;
        if ({rst_meta_n,rst_motor_n}!==2'b11 || t_release-t_meta!=10.0)
            $fatal(1,"reset stage 2");
        release_checked=1;
        $display("RESET join=%0.3f ns meta=%0.3f ns motor=%0.3f ns (ideal RTL)",t_join,t_meta,t_release);
    end
    // Optional small trace of the real E203 handler. No free-running clocks.
    wire gpio_break = dut.break_async_i;
    wire [5:0] gates = {hi,lo};
    wire fault_break = `C.fault_q[0];
    wire pending_break = `C.pending_q[2];
    wire irq_motor = `B.irq_motor;
    wire irq_cpu = `B.irq_o;
    wire clear_break = `C.clear_irq[2];
    wire [15:0] pending = `C.pending_q;
    initial if ($test$plusargs("irq_wave")) begin
        $dumpfile("cpu_irq.vcd");
        $dumpvars(0, rst_sysclk, rst_mclk, rst_top_n, first_motor_after_top, rst_join_n, rst_meta_n, rst_motor_n,
                  gpio_break, gates, fault_break, pending_break, irq_motor,
                  irq_cpu, pending, clear_break, traps, claims, completes, clears);
    end
    reg s2_seen=0;
    // A separate boot exercises S2 while both legs are active and before
    // the self-test writes GPIO3. Stop at PLIC claim, before the firmware
    // would see a deliberately out-of-order event in its scripted sequence.
    initial if ($test$plusargs("S2")) begin
        wait(`C.running===1'b1 && (|hi)===1'b1 && (|lo)===1'b1);
        @(negedge mclk); #1.3;
        if (dut.gpio_out[3]!==0 || dut.break_async_i!==0 || claims || !(|hi) || !(|lo))
            $fatal(1,"S2 precondition");
        break_btn=1; #0.1;
        if ({hi,lo}!==0 || dut.break_async_i!==1'b1 || `C.u_pwm.fast_armed_q!==0)
            $fatal(1,"H10 did not inhibit immediately");
        s2_seen=1;
        @(posedge mclk); #0.1;
        if (`C.break_sync!==0 || `C.running!==1) $fatal(1,"early status trip");
        @(posedge mclk); #0.1;
        if (`C.break_sync!==1 || `C.running!==0) $fatal(1,"missing two-stage trip");
        #123.3; break_btn=0;
        wait(claims==1); #1;
        if (traps!=1 || `C.pending_q!==16'h0004 || `C.fault_q!==1 ||
            dut.gpio_out[3]!==0 || dut.break_async_i!==0 || `C.running!==0 || {hi,lo}!==0)
            $fatal(1,"S2 source/PLIC/fault lost");
        $display("PASS: S2 SoC GPIO3=0 trip=1 no_restart=1 claim=40");
        $finish;
    end
    always @(hi or lo) if (s2_seen && {hi,lo}!==0)
        $fatal(1,"S2 release glitch");
    // clk50 also runs during reset and before the motor PLL locks.
    always @(posedge clk50 or posedge mclk)
        if ({dut.u_board_io.pad_oe_o,dut.u_board_io.hin_o,dut.u_board_io.lin_o}!==7'b0)
            $fatal(1,"diagnostic motor outputs escaped lockout");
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
        if (|`C.fault_q[3:1]) $fatal(1,"unexpected fault %h",`C.fault_q);
    end
    function automatic [2:0] action_high(input [2:0] h);
        case(h) 1,3:action_high=1;2,6:action_high=2;default:action_high=4;endcase
    endfunction
    function automatic [2:0] action_low(input [2:0] h);
        case(h) 1,5:action_low=2;3,2:action_low=4;default:action_low=1;endcase
    endfunction
    always @(posedge dut.break_async_i) begin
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
        if (!release_checked || !first_motor_after_top) $fatal(1,"reset checks incomplete");
        $display("PASS: E203 BLDC CPU UART=BLDC_OK O13=%0d traps=%0d claims=%0d completes=%0d frames=%0d Hall=%0d phases=%0d sectors=%b max_phase_ticks=%0d Break=1 WFI=1",rsp,traps,claims,completes,frames,halls,phases,seen,worst);
        $finish;
    end
    initial begin #8000000; $fatal(1,"CPU timeout: O13=%0d traps=%0d claims=%0d phase=%0d fault=%h",rsp,traps,claims,phases,`C.fault_q); end
endmodule
