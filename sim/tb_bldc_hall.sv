`timescale 1ns/1ps
module tb_bldc_hall;
    reg clk=0, rst_n=1, apply=0;
    reg [2:0] pins=3;
    reg [7:0] mask=8'h7e;
    wire sample, legal, invalid, changed, evt, preview, preview_valid;
    wire [15:0] seq, next_seq;
    wire [2:0] state_q, next_code;
    integer i;
    always #5 clk=~clk;
    bldc_hall dut (
        .clk_motor_i(clk), .rst_motor_ni(rst_n), .cfg_apply_i(apply), .hall_async_i(pins),
        .valid_mask_next_i(mask), .cfg_changed_o(changed),
        .hall_state_o(state_q), .hall_sample_valid_o(sample), .hall_code_valid_o(legal),
        .hall_invalid_o(invalid), .hall_update_evt_o(evt), .hall_seq_o(seq),
        .update_now_o(preview), .state_next_o(next_code), .seq_next_o(next_seq),
        .code_valid_next_o(preview_valid)
    );
    task tick;
        begin @(posedge clk); #1; end
    endtask
    task set_mask(input [7:0] m);
        begin
            mask=m; apply=1; tick(); apply=0;
            if (sample!==0 || evt!==0 || invalid!==0) $fatal(1,"stale sample on reconfiguration");
        end
    endtask
    initial begin
        #1; rst_n=0; tick(); rst_n=1; repeat(6) tick();
        if ({evt,sample,invalid,legal,seq}!==0) $fatal(1,"samples before mask");
        set_mask(8'h7e);
        tick();
        if (sample!==0) $fatal(1,"early sample");
        if (preview!==1 || next_code!==3 || next_seq!==1) $fatal(1,"preview");
        tick();
        if ({state_q,sample,legal,evt,invalid}!==7'b0111110 || seq!==1) $fatal(1,"first sample");
        // A one-clock sample must appear after synchronization and publication.
        #2; pins=0; tick(); pins=3;
        repeat(2) begin tick(); if (seq!==1 || evt!==0) $fatal(1,"early event"); end
        tick();
        if ({state_q,sample,legal,evt,invalid}!==7'b0001011 || seq!==2) $fatal(1,"single sample lost");
        tick();
        if ({state_q,sample,legal,evt,invalid}!==7'b0111110 || seq!==3) $fatal(1,"return lost");
        repeat(3) begin tick(); if (evt!==0 || seq!==3) $fatal(1,"duplicate event"); end
        pins=7; repeat(4) tick();
        if ({state_q,sample,legal,evt,invalid}!==7'b1111011 || seq!==4) $fatal(1,"illegal code");
        set_mask(8'h81); tick(); tick();
        if (seq!==5 || state_q!==7 || legal!==1) $fatal(1,"programmable mask");
        set_mask(8'h7e); tick(); tick();
        if (seq!==6 || invalid!==1) $fatal(1,"restored mask");
        // Alternate every tick. Check 16-bit wrap without modifying DUT registers.
        for (i=0;i<65540;i=i+1) begin
            pins=i[0]?2:1; tick();
            if (i>=3 && (evt!==1 || state_q!==(i[0]?3'd1:3'd2) ||
                seq!==((i+4)&65535) || legal!==1)) $fatal(1,"stream/wrap i=%0d seq=%0d",i,seq);
        end
        $display("PASS Hall: single-cycle sample, mask, illegal code, streaming and 16-bit sequence wrap");
        $finish;
    end
    initial begin #2000000; $fatal(1,"timeout"); end
endmodule
