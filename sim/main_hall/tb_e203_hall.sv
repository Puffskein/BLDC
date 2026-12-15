`timescale 1ns/1ps
`define MAIN dut.u_soc.e203_soc_ins.u_e203_subsys_top.u_e203_subsys_main
`define BLDC `MAIN.u_e203_subsys_perips.u_bldc
`define CSR `MAIN.u_e203_cpu_top.u_e203_cpu.u_e203_core.u_e203_exu.u_e203_exu_csr
// Run the actual ITCM firmware. No bus master or IRQ is supplied by the test.
// The event test reuses this CPU and the same ICB/PLIC monitors. Only the
// stimuli and expected snapshot fields differ between the two scenarios.
module tb_e203_hall #(parameter integer EVENTS = 0);
    localparam [31:0] CLAIM = 32'h0c20_0004;
    localparam [31:0] ARG = 32'h1004_002c, CMD = 32'h1004_0030,
                      SNAP0 = 32'h1004_0044, SNAP1 = 32'h1004_0048,
                      TICKS = 32'h1004_004c, SPEED = 32'h1004_0050;
    reg clk50 = 0, reset_btn = 1, break_pin = 0;
    reg [2:0] hall = 3'b001;
    wire [2:0] hi, lo;
    always #10 clk50 = ~clk50;
    e203_primer25k_top dut (
        .clk50(clk50), .reset_btn(reset_btn), .uart_rx(1'b1), .uart_tx(),
        .hall_async_i(hall), .break_async_i(break_pin), .hi_on_o(hi), .lo_on_o(lo)
    );
    initial begin
        #2000 reset_btn = 0;
        // Optional simulation shortcut. Only the initial 2 ms lock counter
        // is advanced. The reset tree, RTC, CPU and peripheral run unchanged.
        if ($test$plusargs("fast_lock")) begin
            wait (dut.u_soc.clk_unit.lock_sync == 2'b11);
            @(negedge clk50);
            dut.u_soc.clk_unit.lock_count = 17'd99998;
            $display("SIM: accelerated PLL lock qualification");
        end else $display("SIM: full PLL lock qualification");
    end
    integer rtc_reset_edges = 0;
    always @(posedge dut.u_soc.lfextclk)
        if (dut.u_soc.reset_n === 1'b0) rtc_reset_edges = rtc_reset_edges + 1;
    always @(posedge dut.u_soc.reset_n)
        if (rtc_reset_edges < 4) $fatal(1, "insufficient RTC reset edges");

    // Count physical input sample intervals without observing the speed RTL.
    // A constant filter length adds identical latency to successive edges.
    integer ticks = 0, last_tick = 0, expected_ticks = 0, edges = 0;
    reg [2:0] previous = 3'b001;
    always @(posedge `BLDC.clk_motor_i) begin
        if ({hi,lo,`BLDC.hi_on_o,`BLDC.lo_on_o} !== 12'd0)
            $fatal(1, "nonzero or unknown bridge output");
        ticks = ticks + 1;
        if (hall != previous) begin
            if (edges != 0) expected_ticks = ticks - last_tick;
            last_tick = ticks;
            edges = edges + 1;
            previous = hall;
        end
    end

    integer stage = 0, traps = 0, claims = 0, clears = 0, completes = 0;
    integer o13_count = 0, cycles = 0;
    reg [3:0] reads = 0;
    reg [31:0] o13_addr, o13_data, argument = 0;
    reg o13_read, o13_pending = 0, initial_clear = 0;
    reg plic_pending = 0, is_claim, is_complete;
    wire [31:0] rd = `BLDC.icb_rsp_rdata_o;
    wire [31:0] wd = `BLDC.icb_cmd_wdata_i;
    wire [31:0] addr = `BLDC.icb_cmd_addr_i;
    wire [15:0] expected_pending = (!EVENTS || stage==0) ? 16'h2 :
                                  (stage==1 ? 16'h1 : 16'h4);
    wire expected_fault = EVENTS && stage==2;

    // A compact, optional waveform. Trace accepted transfers with one-cycle
    // markers and omit fast clocks, CPU internals and all unrelated buses.
    reg [31:0] claim_id = 0, complete_id = 0;
    reg [15:0] clear_mask = 0;
    initial if ($test$plusargs("vcd")) begin
        if (EVENTS) $dumpfile("tb_e203_events.vcd");
        else $dumpfile("tb_e203_hall.vcd");
        $dumpvars(0, hall, break_pin, hi, lo, claim_id, complete_id, clear_mask,
                  `BLDC.u_core.hall, `BLDC.u_core.hall_seq, `BLDC.u_core.hall_evt,
                  `BLDC.u_core.speed_ok, `BLDC.u_core.ticks, `BLDC.u_core.period_evt,
                  `BLDC.u_core.trip, `BLDC.u_core.faults, `BLDC.u_core.pending,
                  `BLDC.irq_o, `MAIN.plic_ext_irq);
    end

    // Firmware writes HAL1..HAL4 to its argument register. Do not change the
    // pins until the CPU's previous store has received a good ICB response.
    task automatic marker(input [31:0] data);
        begin
            if ((EVENTS && stage!=0) || !initial_clear ||
                data !== (32'h48414c31 + stage) || completes != stage ||
                claims != stage || traps != stage || clears != stage || edges != stage)
                $fatal(1, "bad marker/order data=%h stage=%0d",data,stage);
            if (`BLDC.irq_o !== 0 || `MAIN.plic_ext_irq !== 0)
                $fatal(1, "interrupt still active at marker %h",data);
            stage = stage + 1;
            reads = 0;
            if (!EVENTS) case (stage)
                1: hall <= 3'b011;
                2: hall <= 3'b010;
                3: hall <= 3'b110;
                4: begin
                    $display("PASS: tb_e203_hall traps=%0d claim40=%0d clear=%0d complete40=%0d O13=%0d CPU_cycles=%0d outputs=off",
                             traps,claims,clears,completes,o13_count,cycles);
                    $finish;
                end
                default: $fatal(1, "extra marker");
            endcase
        end
    endtask

    always @(posedge `BLDC.clk_bus_i) if (`BLDC.rst_bus_ni === 1'b1) begin
        cycles = cycles + 1;
        claim_id <= 0;
        complete_id <= 0;
        clear_mask <= 0;
        if (`CSR.cmt_cause_ena) begin
            if (`CSR.cmt_cause !== 32'h8000_000b || traps + 1 != stage ||
                `BLDC.irq_o !== 1'b1)
                $fatal(1, "unexpected CPU trap cause=%h epc=%h stage=%0d",
                       `CSR.cmt_cause,`CSR.cmt_epc,stage);
            traps = traps + 1;
        end
        // Sample response handshakes before commands to allow back-to-back
        // traffic. Both these target interfaces use one registered response.
        if (`MAIN.plic_icb_rsp_valid && `MAIN.plic_icb_rsp_ready) begin
            if (!plic_pending || `MAIN.plic_icb_rsp_err !== 0) $fatal(1,"bad PLIC response");
            plic_pending = 0;
            if (is_claim) begin
                if (traps != claims+1 || `MAIN.plic_icb_rsp_rdata !== 32'd40)
                    $fatal(1,"bad PLIC claim value=%h",`MAIN.plic_icb_rsp_rdata);
                claim_id <= `MAIN.plic_icb_rsp_rdata;
                claims = claims + 1;
            end
            if (is_complete) begin
                if (clears != completes+1 || `BLDC.irq_o !== 0)
                    $fatal(1,"PLIC completion before peripheral cleared");
                completes = completes + 1;
                $display("ISR %0d mcause=8000000b claim=40 Hall=%b seq=%0d ticks=%0d valid=%0d pending=%h CLEAR_IRQ complete=40",
                         stage,hall,edges+1,expected_ticks,(edges>=2),expected_pending);
            end
        end
        if (`MAIN.plic_icb_cmd_valid && `MAIN.plic_icb_cmd_ready) begin
            if (plic_pending) $fatal(1, "unexpected second PLIC request");
            plic_pending = 1;
            is_claim = `MAIN.plic_icb_cmd_addr == CLAIM && `MAIN.plic_icb_cmd_read;
            is_complete = `MAIN.plic_icb_cmd_addr == CLAIM && !`MAIN.plic_icb_cmd_read;
            if (is_complete && (`MAIN.plic_icb_cmd_wdata !== 32'd40 ||
                `MAIN.plic_icb_cmd_wmask !== 4'hf || `BLDC.irq_o !== 0))
                $fatal(1,"bad PLIC completion");
            if (is_complete) complete_id <= `MAIN.plic_icb_cmd_wdata;
        end
        if (`BLDC.icb_rsp_valid_o && `BLDC.icb_rsp_ready_i) begin
            if (!o13_pending || `BLDC.icb_rsp_err_o !== 0)
                $fatal(1,"bad O13 response addr=%h",o13_addr);
            o13_pending = 0;
            if (!o13_read && o13_addr==ARG) begin
                argument = o13_data;
                if (argument[31:16]==16'hdead) $fatal(1,"firmware failed %h",argument);
                if (argument[31:8]==24'h48414c) marker(argument);
            end
            if (!o13_read && o13_addr==CMD) begin
                if (o13_data[2:0]==0) $fatal(1,"feedback firmware attempted START");
                if (o13_data[2:0]==2) begin
                    if (claims != stage || reads != 4'hf ||
                        argument[15:0] !== expected_pending) $fatal(1,"bad CLEAR_IRQ sequence");
                    clear_mask <= argument[15:0];
                    if (stage == 0) begin
                        if (initial_clear) $fatal(1,"duplicate initial clear");
                        initial_clear = 1;
                        $display("Initial snapshot Hall=001 seq=1 ticks=0 valid=0 CLEAR_IRQ");
                    end else begin
                        if (clears+1 != stage) $fatal(1,"duplicate ISR clear");
                        clears = clears + 1;
                    end
                end
            end
            if (o13_read && claims==stage) case (o13_addr)
                SNAP0: begin
                    if (rd[15:0] !== edges+1 || rd[18:16] !== hall ||
                        rd[20:19] !== 2'b11 ||
                        rd[31:21] !== {7'd0,expected_fault,expected_fault,2'b00})
                        $fatal(1,"bad Hall snapshot %h at stage %0d",rd,stage);
                    reads[0] = 1;
                end
                SNAP1: begin
                    if (rd !== {16'b0,expected_pending})
                        $fatal(1,"pending=%h expected=%h",rd,expected_pending);
                    reads[1] = 1;
                end
                TICKS: begin
                    if (rd !== expected_ticks)
                        $fatal(1,"period=%0d expected=%0d",rd,expected_ticks);
                    reads[2] = 1;
                end
                SPEED: begin
                    if (rd !== (edges>=2 ? 32'd1 : 32'd0))
                        $fatal(1,"speed status %h at edge %0d",rd,edges);
                    reads[3] = 1;
                end
            endcase
        end
        if (`BLDC.icb_cmd_valid_i && `BLDC.icb_cmd_ready_o) begin
            if (o13_pending || addr[31:12] !== 20'h10040)
                $fatal(1,"bad O13 request %h",addr);
            o13_pending = 1;
            o13_count = o13_count + 1;
            o13_addr = addr;
            o13_read = `BLDC.icb_cmd_read_i;
            o13_data = wd;
            if (!o13_read && `BLDC.icb_cmd_wmask_i !== 4'hf)
                $fatal(1,"expected 32-bit store at %h",addr);
        end
    end
    initial begin
        #5000000;
        $fatal(1,"timeout stage=%0d cycles=%0d O13=%0d traps=%0d claims=%0d irq=%b plic=%b",
               stage,cycles,o13_count,traps,claims,`BLDC.irq_o,`MAIN.plic_ext_irq);
    end
endmodule
`undef MAIN
`undef BLDC
`undef CSR
