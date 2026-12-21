`timescale 1ns/1ps
`default_nettype none
// Both master ports are stimulus. The O13 decoder, CDC, motor and PLIC are RTL.
module plic_fixture(input wire clk,rst_n,source40,output wire irq);
    localparam [31:0] PRIORITY40 = 32'h0c00_00a0;
    localparam [31:0] PENDING1   = 32'h0c00_1004;
    localparam [31:0] ENABLE1    = 32'h0c00_2004;
    localparam [31:0] THRESHOLD  = 32'h0c20_0000;
    localparam [31:0] CLAIM      = 32'h0c20_0004;
    localparam [31:0] MASK40     = 32'h0000_0100;

    reg valid = 0, rd = 0, ready = 0;
    reg [31:0] addr = 0, wdata = 0;
    wire accept, response, fault;
    wire [31:0] rdata;
    integer rises = 0;
    always @(posedge irq) if (rst_n) rises = rises + 1;


    e203_subsys_plic dut (
        .clk(clk),.rst_n(rst_n),.plic_ext_irq(irq),.pwm0_irq_0(source40),
        .plic_icb_cmd_valid(valid), .plic_icb_cmd_ready(accept),
        .plic_icb_cmd_addr(addr),.plic_icb_cmd_read(rd),
        .plic_icb_cmd_wdata(wdata),.plic_icb_cmd_wmask(4'hf),
        .plic_icb_rsp_valid(response),.plic_icb_rsp_ready(ready),
        .plic_icb_rsp_rdata(rdata),.plic_icb_rsp_err(fault),
        .wdg_irq_a(1'b0),
        .rtc_irq_a(1'b0),
        .qspi0_irq(1'b0),
        .qspi1_irq(1'b0),
        .qspi2_irq(1'b0),
        .uart0_irq(1'b0),
        .uart1_irq(1'b0),
        .pwm0_irq_1(1'b0),
        .pwm0_irq_2(1'b0),
        .pwm0_irq_3(1'b0),
        .pwm1_irq_0(1'b0),
        .pwm1_irq_1(1'b0),
        .pwm1_irq_2(1'b0),
        .pwm1_irq_3(1'b0),
        .pwm2_irq_0(1'b0),
        .pwm2_irq_1(1'b0),
        .pwm2_irq_2(1'b0),
        .pwm2_irq_3(1'b0),
        .i2c_mst_irq(1'b0),
        .gpio_irq_0(1'b0),
        .gpio_irq_1(1'b0),
        .gpio_irq_2(1'b0),
        .gpio_irq_3(1'b0),
        .gpio_irq_4(1'b0),
        .gpio_irq_5(1'b0),
        .gpio_irq_6(1'b0),
        .gpio_irq_7(1'b0),
        .gpio_irq_8(1'b0),
        .gpio_irq_9(1'b0),
        .gpio_irq_10(1'b0),
        .gpio_irq_11(1'b0),
        .gpio_irq_12(1'b0),
        .gpio_irq_13(1'b0),
        .gpio_irq_14(1'b0),
        .gpio_irq_15(1'b0),
        .gpio_irq_16(1'b0),
        .gpio_irq_17(1'b0),
        .gpio_irq_18(1'b0),
        .gpio_irq_19(1'b0),
        .gpio_irq_20(1'b0),
        .gpio_irq_21(1'b0),
        .gpio_irq_22(1'b0),
        .gpio_irq_23(1'b0),
        .gpio_irq_24(1'b0),
        .gpio_irq_25(1'b0),
        .gpio_irq_26(1'b0),
        .gpio_irq_27(1'b0),
        .gpio_irq_28(1'b0),
        .gpio_irq_29(1'b0),
        .gpio_irq_30(1'b0),
        .gpio_irq_31(1'b0)
    );
    always @(posedge clk) if (response && fault) $fatal(1,"PLIC bus error");
    task automatic icb(input bit read_cmd, input [31:0] address,
                       input [31:0] value, input integer stall);
        reg [31:0] saved;
        begin
            @(negedge clk);
            valid = 1;
            addr = address;
            rd = read_cmd;
            wdata = read_cmd ? 0 : value;
            do @(posedge clk); while (accept !== 1'b1);
            @(negedge clk);
            valid = 0;
            addr = 0;
            rd = 0;
            wdata = 0;
            while (response !== 1'b1) @(negedge clk);
            saved = rdata;
            repeat (stall) begin
                @(negedge clk);
                if (response !== 1 || rdata !== saved)
                    $fatal(1, "Response changed under backpressure at %h", address);
            end
            if (read_cmd && rdata !== value)
                $fatal(1, "Read %08h got %08h expected %08h", address, rdata, value);
            ready = 1;
            @(posedge clk);
            @(negedge clk);
            ready = 0;
            if (response !== 0) $fatal(1, "Unexpected extra response");
        end
    endtask

    task automatic quiet(input integer cycles);
        repeat (cycles) begin
            @(negedge clk);
            if (irq !== 0) $fatal(1, "Unexpected IRQ");
        end
    endtask


    task automatic setup;
        begin
            icb(0,PRIORITY40,1,0); icb(0,THRESHOLD,0,0);
            icb(0,ENABLE1,MASK40,0); icb(1,ENABLE1,MASK40,0);
        end
    endtask
    task automatic claim;
        begin
            wait(irq===1'b1);
            icb(1,PENDING1,MASK40,0);
            icb(1,CLAIM,40,2);
            icb(1,PENDING1,0,0);
        end
    endtask
    task automatic complete;
        begin
            wait(source40===1'b0);
            repeat(3) @(negedge clk);
            icb(0,CLAIM,40,0);
            quiet(10); icb(1,CLAIM,0,0);
        end
    endtask
endmodule

module tb_bldc_o13;
    reg clk=0, rst_n=0, motorclk=0, safety=1, brake=0;
    reg [2:0] hall=1;
    always #27.778 clk=~clk;
    always #5 motorclk=~motorclk;
    wire [2:0] hi,lo;
    wire source40,ext_irq;
    plic_fixture plic(clk,rst_n,source40,ext_irq);
    reg cmd_valid = 0, cmd_read = 1, rsp_ready = 0;
    reg [31:0] addr = 0, wdata = 0;
    reg [3:0] wmask = 4'hf;
    wire cmd_ready, rsp_valid, rsp_err;
    wire [31:0] rdata;
    integer accepted = 0, responded = 0;

    // All other input ports are tied by a generated include from the RTL header.
    // This avoids undriven peripheral inputs in this fabric-level test.
    e203_subsys_perips dut (
`include "perips_inputs.svh"
        .hi_on_o(hi),.lo_on_o(lo),.pwm0_irq_0(source40),
        .ppi_icb_cmd_ready(cmd_ready), .ppi_icb_rsp_valid(rsp_valid),
        .ppi_icb_rsp_err(rsp_err), .ppi_icb_rsp_rdata(rdata)
    );

    always @(posedge clk) if (rst_n) begin
        if (cmd_valid && cmd_ready) accepted = accepted + 1;
        if (rsp_valid && rsp_ready) responded = responded + 1;
    end


    task automatic issue(input [31:0] address, input bit read_access);
        @(negedge clk);
        addr = address; cmd_read = read_access; cmd_valid = 1;
        do @(posedge clk); while (cmd_ready !== 1'b1);
        @(negedge clk); cmd_valid = 0;
    endtask

    task automatic consume_ok(input [31:0] expected, input bit check_data);
        wait (rsp_valid === 1'b1);
        @(negedge clk);
        if (rsp_err !== 0 || (check_data && rdata !== expected))
            $fatal(1, "retained peripheral readback failed: data=%h", rdata);
        rsp_ready = 1;
        @(negedge clk); rsp_ready = 0;
    endtask

    task automatic consume_error(input integer stall_cycles);
        wait (rsp_valid === 1'b1);
        repeat (stall_cycles + 1) begin
            @(negedge clk);
            if (rsp_valid !== 1 || rsp_err !== 1 || rdata !== 0)
                $fatal(1, "O13 window response changed under backpressure");
        end
        rsp_ready = 1;
        @(negedge clk); rsp_ready = 0;
    endtask


    localparam [31:0] BASE=32'h10040000;
    task automatic write_reg(input [11:0] off,input [31:0] val);
        begin wdata=val; issue(BASE+off,0); consume_ok(0,0); end
    endtask
    reg [31:0] tmp;
    task automatic read_reg(input [11:0] off);
        begin
            issue(BASE+off,1); wait(rsp_valid===1);
            @(negedge clk); tmp=rdata;
            if(rsp_err || (^tmp)===1'bx) $fatal(1,"invalid PPI read %h",off);
            rsp_ready=1; @(negedge clk); rsp_ready=0;
        end
    endtask
    task automatic transaction(input [11:0] off,input [31:0] val,input [7:0] done);
        begin
            write_reg(8,done*17); write_reg(off,val); tmp=0;
            while ((tmp & done)==0) read_reg(8);
            if(tmp & (done<<4)) $fatal(1,"rejected %h",off);
            read_reg(12);
            if(tmp[7:0]!==0) $fatal(1,"wrong result %h",tmp);
        end
    endtask
    task automatic command(input [2:0] op,input [31:0] arg);
        begin write_reg('h2c,arg); transaction('h30,op,2); end
    endtask
    task automatic service(input [15:0] cause);
        begin
            plic.claim();
            transaction('h34,1,4); read_reg('h48);
            if(tmp!==cause) $fatal(1,"claim=40 expected=%h actual=%h",cause,tmp);
            read_reg('h44);
            if (cause==2 && tmp[18:0]!==19'h30002) $fatal(1,"Hall snapshot %h",tmp);
            if (cause==4 && (!tmp[24] || !tmp[23])) $fatal(1,"Break missing");
            command(2,cause); plic.complete();
            $display("PASS O13 claim=40 cause=%h clear/complete, no duplicate",cause);
        end
    endtask
    initial begin
        repeat(4) @(negedge clk); rst_n=1;
        repeat(18) @(negedge clk);
        issue(BASE,1); wait(rsp_valid===1); repeat(4) @(negedge clk);
        consume_ok(32'h424c4402,1);
        issue(BASE+1,1); consume_error(2);
        issue(BASE+'hffc,1); consume_error(3);
        wdata=155; issue(32'h10013018,0); consume_ok(0,0);
        issue(32'h10013018,1); consume_ok(155,1);
        wdata=32'ha5a55a5a; issue(32'h1001200c,0); consume_ok(0,0);
        issue(32'h1001200c,1); consume_ok(32'ha5a55a5a,1);
        // Master reset cancels a stalled O13 response.
        issue(BASE,1); wait(rsp_valid===1);
        @(negedge clk); #1; rst_n=0; repeat(4) @(negedge clk); rst_n=1;
        repeat(20) @(negedge clk);
        if(rsp_valid) $fatal(1,"orphan read");
        plic.setup();
        command(3,1); // clear power-up interlock before configuration
        write_reg('h10,3750); write_reg('h14,7500); write_reg('h18,3000);
        write_reg('h1c,123); write_reg('h20,3); write_reg('h24,'h007e0004);
        transaction('h28,1,1); read_reg('h40);
        if(tmp!==1) $fatal(1,"CFG not applied");
        transaction('h34,1,4); read_reg('h44);
        if(tmp!==32'h00190001) $fatal(1,"initial Hall %h",tmp);
        command(2,2); command(4,7);
        command(1,{7'b0,16'd1,3'b001,6'b00_11_01});
        command(0,0);
        if ({hi,lo}!==6'b001010) $fatal(1,"logical drive missing");
        service(1); // actual PWM frame, no forced interrupt
        hall=3; service(2);
        if ({hi,lo}!==0) $fatal(1,"Hall did not revoke phase");
        command(1,{7'b0,16'd2,3'b011,6'b11_00_01});
        if ({hi,lo}!==6'b001100) $fatal(1,"phase change missing");
        @(negedge motorclk); #1 brake=1; #3 brake=0;
        service(4);
        if({hi,lo}!==0 || plic.rises!=3 || accepted!=responded+1) $fatal(1,"end accounting");
        $display("PASS O13+PLIC PWM/Hall/Break interrupts=3 PPI accepted=%0d responded=%0d cancelled=1",accepted,responded);
        $finish;
    end
    initial begin #350000; $fatal(1,"O13 timeout addr=%h irq=%b%b",addr,source40,ext_irq); end
endmodule
`default_nettype wire
