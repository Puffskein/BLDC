`timescale 1ns/1ps
// Stimulus enters the real peripheral fabric, not an extracted response model.
module tb_reserved;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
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
                $fatal(1, "reserved window response changed under backpressure");
        end
        rsp_ready = 1;
        @(negedge clk); rsp_ready = 0;
    endtask

    initial begin
        repeat (3) @(negedge clk); rst_n = 1;
        // Read, write, zero mask, unaligned and end-of-window all return errors.
        issue(32'h10040000, 1); consume_error(7);
        issue(32'h10040004, 0); consume_error(0);
        wmask = 0;
        issue(32'h10040008, 0); consume_error(1);
        issue(32'h10040001, 1); consume_error(2);
        issue(32'h10040fff, 1); consume_error(1);

        // Continuous valid requests while responses flow: exactly one per beat.
        @(negedge clk);
        rsp_ready = 1; addr = 32'h10040010; cmd_read = 1; cmd_valid = 1;
        repeat (20) begin
            do @(posedge clk); while (cmd_ready !== 1'b1);
        end
        @(negedge clk); cmd_valid = 0;
        wait (responded == accepted);
        @(negedge clk); rsp_ready = 0;
        if (accepted != 25 || responded != 25) $fatal(1, "transaction accounting");

        // Reset must cancel a blocked response, then the slot must be reusable.
        issue(32'h10040000, 0);
        wait (rsp_valid === 1'b1);
        @(negedge clk); rst_n = 0;
        repeat (3) @(negedge clk);
        rst_n = 1;
        repeat (4) @(negedge clk);
        if (rsp_valid !== 0) $fatal(1, "stale response survived reset");
        issue(32'h10040000, 1); consume_error(3);
        if (accepted != 27 || responded != 26) $fatal(1, "reset cancellation accounting");

        // Adjacent, retained peripherals must still decode and respond normally.
        wmask = 4'hf; wdata = 155;
        issue(32'h10013018, 0); consume_ok(0, 0);
        issue(32'h10013018, 1); consume_ok(155, 1);
        wdata = 32'ha5a55a5a;
        issue(32'h1001200c, 0); consume_ok(0, 0);
        issue(32'h1001200c, 1); consume_ok(32'ha5a55a5a, 1);
        if (accepted != 31 || responded != 30) $fatal(1, "peripheral accounting");
        $display("PASS: reserved window accepted=%0d responded=%0d cancelled=1", accepted, responded);
        $finish;
    end
    initial begin
        #100000;
        $fatal(1, "reserved test timeout addr=%h accepted=%0d responded=%0d cmd_v/r=%b%b rsp_v/r=%b%b pending=%b",
               addr, accepted, responded, cmd_valid, cmd_ready, rsp_valid, rsp_ready, dut.reserved_rsp_pending);
    end
endmodule
