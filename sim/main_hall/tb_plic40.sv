`timescale 1ns/1ps
// Use the original PLIC wrapper, gateway and register slices. The ICB master
// and the synchronized peripheral level are the only stimuli.
module tb_plic40;
    localparam [31:0] PRIORITY40 = 32'h0c00_00a0;
    localparam [31:0] PENDING1   = 32'h0c00_1004;
    localparam [31:0] ENABLE1    = 32'h0c00_2004;
    localparam [31:0] THRESHOLD  = 32'h0c20_0000;
    localparam [31:0] CLAIM      = 32'h0c20_0004;
    localparam [31:0] MASK40     = 32'h0000_0100;

    reg clk = 0, rst_n = 0, source40 = 0;
    reg valid = 0, rd = 0, ready = 0;
    reg [31:0] addr = 0, wdata = 0;
    wire accept, response, irq;
    wire [31:0] rdata;
    integer rises = 0;
    always #27.778 clk = ~clk;
    always @(posedge irq) if (rst_n) rises = rises + 1;
    initial #30000 $fatal(1, "Timeout in PLIC40 test");

    sirv_plic_top dut (
        .clk(clk), .rst_n(rst_n),
        .i_icb_cmd_valid(valid), .i_icb_cmd_ready(accept),
        .i_icb_cmd_addr(addr), .i_icb_cmd_read(rd), .i_icb_cmd_wdata(wdata),
        .i_icb_rsp_valid(response), .i_icb_rsp_ready(ready), .i_icb_rsp_rdata(rdata),
        .io_devices_0_0(1'b0), .io_devices_0_1(1'b0), .io_devices_0_2(1'b0), .io_devices_0_3(1'b0),
        .io_devices_0_4(1'b0), .io_devices_0_5(1'b0), .io_devices_0_6(1'b0), .io_devices_0_7(1'b0),
        .io_devices_0_8(1'b0), .io_devices_0_9(1'b0), .io_devices_0_10(1'b0), .io_devices_0_11(1'b0),
        .io_devices_0_12(1'b0), .io_devices_0_13(1'b0), .io_devices_0_14(1'b0), .io_devices_0_15(1'b0),
        .io_devices_0_16(1'b0), .io_devices_0_17(1'b0), .io_devices_0_18(1'b0), .io_devices_0_19(1'b0),
        .io_devices_0_20(1'b0), .io_devices_0_21(1'b0), .io_devices_0_22(1'b0), .io_devices_0_23(1'b0),
        .io_devices_0_24(1'b0), .io_devices_0_25(1'b0), .io_devices_0_26(1'b0), .io_devices_0_27(1'b0),
        .io_devices_0_28(1'b0), .io_devices_0_29(1'b0), .io_devices_0_30(1'b0), .io_devices_0_31(1'b0),
        .io_devices_0_32(1'b0), .io_devices_0_33(1'b0), .io_devices_0_34(1'b0), .io_devices_0_35(1'b0),
        .io_devices_0_36(1'b0), .io_devices_0_37(1'b0), .io_devices_0_38(1'b0), .io_devices_0_39(source40),
        .io_devices_0_40(1'b0), .io_devices_0_41(1'b0), .io_devices_0_42(1'b0), .io_devices_0_43(1'b0),
        .io_devices_0_44(1'b0), .io_devices_0_45(1'b0), .io_devices_0_46(1'b0), .io_devices_0_47(1'b0),
        .io_devices_0_48(1'b0), .io_devices_0_49(1'b0), .io_devices_0_50(1'b0), .io_devices_0_51(1'b0),
        .io_harts_0_0(irq)
    );

    // value is the write data or the expected read data. Apply backpressure
    // on selected reads and check the entire response throughout the stall.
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
            if (read_cmd && address == CLAIM)
                $display("CLAIM request: prior response=%08h current ID=%0d clear40=%b",
                         rdata, dut.u_sirv_plic_man.plic_irq_id,
                         dut.u_sirv_plic_man.icb_claim_irq[40]);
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

    task automatic service(input integer n, input integer stall);
        begin
            repeat (5) @(negedge clk);
            if (irq !== 1 || rises != n) $fatal(1, "Missing or duplicate IRQ #%0d", n);
            // Do not let the previous response happen to equal 40. Pending
            // reads as 0x100, and the next claim must use the new value 40.
            icb(1, PENDING1, MASK40, 0);
            icb(1, CLAIM, 40, stall);
            // The input stays high. Claim must clear the PLIC pending bit;
            // the gateway must wait for complete before accepting it again.
            icb(1, PENDING1, 0, 0);
            quiet(3);
            source40 = 0;  // Model a completed W1C at the peripheral.
            quiet(3);
            icb(0, CLAIM, 40, 0);
            quiet(8);
            icb(1, PENDING1, 0, 0);
            icb(1, CLAIM, 0, 0);
            if (rises != n) $fatal(1, "Claim #%0d caused a duplicate", n);
            $display("Event %0d: claimed 40, pending cleared, completed, idle", n);
        end
    endtask

    initial begin
        repeat (5) @(negedge clk);
        rst_n = 1;
        quiet(3);
        icb(0, PRIORITY40, 1, 0);
        icb(1, PRIORITY40, 1, 0);
        icb(0, THRESHOLD, 0, 0);
        // Byte offset produced for source 40 by the stock BSP. This
        // wrapper decodes complete addresses and has no byte-enable port.
        icb(0, ENABLE1 + 1, 32'h0101_0101, 0);
        icb(1, ENABLE1, 0, 0);
        source40 = 1;
        quiet(6);
        icb(1, PENDING1, MASK40, 0);
        icb(0, THRESHOLD, 1, 0);
        icb(0, ENABLE1, MASK40, 0);
        icb(1, ENABLE1, MASK40, 0);
        quiet(5);
        $display("ID40: +0x2005 ignored, +0x2004 bit 8 enabled, threshold test OK");
        icb(0, THRESHOLD, 0, 0);
        service(1, 0);
        source40 = 1;
        service(2, 3);
        $display("PASS tb_plic40: two IRQ40 events, no duplicates");
        $finish;
    end
endmodule
