`timescale 1ns/1ps
// Single-bit level synchronizer. Stage 1 must have no functional fanout.
module bldc_cdc_sync (
    input wire clk_i, input wire rst_ni, input wire async_i,
    output wire sync_o
);
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg meta_q, sync_q;
    always @(posedge clk_i or negedge rst_ni)
        if (!rst_ni) begin meta_q <= 1'b0; sync_q <= 1'b0; end
        else begin meta_q <= async_i; sync_q <= meta_q; end
    assign sync_o = sync_q;
endmodule

// Asynchronous assertion, two local clock edges before reset release.
module bldc_cdc_reset_sync (
    input wire clk_i, input wire async_rst_ni, output wire rst_no
);
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg release_meta_q, release_q;
    always @(posedge clk_i or negedge async_rst_ni)
        if (!async_rst_ni) begin release_meta_q <= 1'b0; release_q <= 1'b0; end
        else begin release_meta_q <= 1'b1; release_q <= release_meta_q; end
    assign rst_no = release_q;
endmodule
