// Common pin-level host and ICB/PLIC monitor for the J 5- and 19-pin SoCs.
// Include once per testbench, after its DUT, clock aliases and boot counters.
    wire rx_valid=`P.u_sirv_uart0_top.u_sirv_uart.rxq_io_deq_valid;
    wire [7:0] rx_byte=`P.u_sirv_uart0_top.u_sirv_uart.rxq_io_deq_bits;
    integer uart_sent=0,uart_pops=0,uart_claims=0,uart_completes=0;
    integer console_stops=0,console_snaps=0;
    reg console_active=0;
    reg [7:0] wanted[0:255];
    reg [7:0] consumed_byte=0;
    wire rx_pop=rx_valid && `P.u_sirv_uart0_top.u_sirv_uart.rxq_io_deq_ready;
    wire uart_irq=`P.uart0_irq;
    always @(posedge bclk) if (`P.rst_n===1'b1) begin
        if (console_active && `P.uart0_icb_cmd_valid && `P.uart0_icb_cmd_ready &&
            `P.uart0_icb_cmd_read && `P.uart0_icb_cmd_addr[7:0]==8'h04 && rx_valid!==1)
            $fatal(1,"empty UART read");
        if (rx_pop) begin
            if (uart_pops>=uart_sent || rx_byte!==wanted[uart_pops])
                $fatal(1,"UART pop %0d got=%h expected=%h",uart_pops,rx_byte,wanted[uart_pops]);
            consumed_byte=rx_byte;
            uart_pops=uart_pops+1;
        end
        if (`CSR.cmt_cause_ena) begin
            if (`CSR.cmt_cause!==32'h8000000b) $fatal(1,"trap %h",`CSR.cmt_cause);
            traps=traps+1;
        end
        if (`P.expl_axi_icb_cmd_valid && `P.expl_axi_icb_cmd_ready) begin
            if (`P.expl_axi_icb_cmd_read) reads=reads+1;
            else begin
                writes=writes+1;
                if (console_active) begin
                    // submit() clears the selected mailbox's sticky flags before each request.
                    case (`P.expl_axi_icb_cmd_addr[11:0])
                        12'h008: if (`P.expl_axi_icb_cmd_wdata!==32'h44 && `P.expl_axi_icb_cmd_wdata!==32'h88)
                            $fatal(1,"unexpected FLAGS write");
                        12'h034,12'h038: begin
                            if (`P.expl_axi_icb_cmd_wdata!==1) $fatal(1,"console write data");
                            if (`P.expl_axi_icb_cmd_addr[11:0]==12'h034) console_snaps=console_snaps+1;
                            else console_stops=console_stops+1;
                        end
                        default: $fatal(1,"unexpected console write");
                    endcase
                end
                if (`P.expl_axi_icb_cmd_addr[11:0]==12'h030 && `P.expl_axi_icb_cmd_wdata==2) clears=clears+1;
            end
        end
        if (`P.expl_axi_icb_rsp_valid && `P.expl_axi_icb_rsp_ready) begin
            rsp=rsp+1;
            if (`P.expl_axi_icb_rsp_err!==0) $fatal(1,"O13 error");
        end
        if (pending_claim && `MAIN.plic_icb_rsp_valid && `MAIN.plic_icb_rsp_ready) begin
            pending_claim=0;
            if (console_active) begin
                if (`MAIN.plic_icb_rsp_rdata!==3) $fatal(1,"UART claim %h",`MAIN.plic_icb_rsp_rdata);
                uart_claims=uart_claims+1;
            end else begin
                if (`MAIN.plic_icb_rsp_rdata!==40) $fatal(1,"claim %h",`MAIN.plic_icb_rsp_rdata);
                claims=claims+1;
                $display("claim40=%0d hall=%b pending=%h t=%0t",claims,hall,`C.pending_q,$time);
            end
        end
        if (`MAIN.plic_icb_cmd_valid && `MAIN.plic_icb_cmd_ready &&
            `MAIN.plic_icb_cmd_addr[23:0]==24'h200004) begin
            if (`MAIN.plic_icb_cmd_read) pending_claim=1;
            else if (console_active) begin
                if (`MAIN.plic_icb_cmd_wdata!==3 || uart_completes>=uart_claims)
                    $fatal(1,"bad UART complete");
                uart_completes=uart_completes+1;
            end else begin
                if (`MAIN.plic_icb_cmd_wdata!==40 || `B.irq_o!==0) $fatal(1,"bad complete");
                completes=completes+1;
            end
        end
    end
    always @(posedge mclk) if (console_active)
        if ({hi,lo}!==0 || `C.running!==0 || `C.fault_q!==1)
            $fatal(1,"UART command changed latched trip or drive requests");

    always @(negedge tx)
        if (!reset_btn && dut.u_soc.reset_n !== 1'b1)
            $display("UART transition during SoC reset at %0t reset_n=%b tx=%b",
                     $time,dut.u_soc.reset_n,tx);
    // Decode as a 115200-baud host, independent of the firmware's integer divisor.
    localparam realtime BIT_NS=1000000000.0/115200.0;
    // 'B' (0x42), LSB first: start and data bit 0 low, then data bit 1 high.
    // Two bit times must each span exactly 174 CPU clocks of 50 ns.
    realtime uart_start, uart_bit_ns;
    initial begin
        wait(!reset_btn);
        wait(dut.u_soc.reset_n === 1'b1);
        wait(tx === 1'b1);
        @(negedge tx); uart_start=$realtime;
        @(posedge tx); uart_bit_ns=($realtime-uart_start)/2.0;
        if (uart_bit_ns != 8700.0) $fatal(1,"UART bit width %0.3f ns",uart_bit_ns);
        $display("UART TX bit=%0.3f ns baud=%0.2f host=115200",uart_bit_ns,1.0e9/uart_bit_ns);
    end
    task send_text(input string request);
        integer n,k;
        reg [7:0] value;
        begin
            for(n=0;n<request.len();n=n+1) begin
                if (uart_sent>=256) $fatal(1,"host scoreboard full");
                value=request[n];
                wanted[uart_sent]=value;
                uart_sent=uart_sent+1;
                rx=0;
                for(k=0;k<8;k=k+1) begin #(BIT_NS); rx=value[k]; end
                #(BIT_NS); rx=1;
                #(BIT_NS);
            end
        end
    endtask
    task expect_text(input string reply);
        integer j,k;
        reg [7:0] c;
        begin
            for(j=0;j<reply.len();j=j+1) begin
                @(negedge tx); #(BIT_NS/2);
                if (tx!==0) $fatal(1,"UART start");
                for(k=0;k<8;k=k+1) begin #(BIT_NS); c[k]=tx; end
                #(BIT_NS);
                if (tx!==1 || c!==reply[j])
                    $fatal(1,"UART mismatch %0d got=%h expected=%h",j,c,reply[j]);
            end
            $write("UART reply verified: %s",reply);
        end
    endtask
    task exchange(input string request, input string reply);
        // A reply can start while the host is still sending the LF of CRLF.
        fork
            send_text(request);
            expect_text(reply);
        join
    endtask
    task verify_console;
        begin
            console_active=1;
            #(BIT_NS/3);
            exchange("rpm 1200\015\012","OK RPM 1200\015\012");
            exchange("RPM 65536\012","ERR RANGE\015\012");
            exchange("STATUS\012","TARGET=1200 RUN=0 FAULT=1\015\012");
            exchange("STOP\015","OK STOP\015\012");
            exchange("STATUS\015","TARGET=0 RUN=0 FAULT=1\015\012");
            exchange("\245\012","ERR CMD\015\012");
            exchange("HELP\012","RPM 0..65535 | STATUS | STOP | HELP\015\012");
            exchange("RPM 0\012","OK STOP\015\012");
            repeat(500) @(posedge bclk);
            if (uart_pops!=uart_sent || !uart_claims || uart_claims!=uart_completes ||
                traps!=8+uart_claims || pending_claim || rx_valid!==0 || uart_irq!==0 ||
                console_stops!=2 || console_snaps!=4 || reads+writes!=rsp || `MAIN.core_wfi!==1'b1)
                $fatal(1,"console pops=%0d/%0d claims=%0d completes=%0d stops=%0d snaps=%0d traps=%0d",
                       uart_pops,uart_sent,uart_claims,uart_completes,console_stops,console_snaps,traps);
            $display("UART RX bytes=%0d claim3=%0d complete3=%0d STOP=%0d SNAP=%0d",uart_pops,uart_claims,uart_completes,console_stops,console_snaps);
        end
    endtask
    initial begin
        wait(console_active);
        #3000000;
        if (uart_pops<10 || !uart_completes)
            $fatal(1,"first command timeout: pops=%0d claims=%0d completes=%0d",uart_pops,uart_claims,uart_completes);
    end
