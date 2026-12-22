`timescale 1ns/1ps
`default_nettype none
// The two designs see the same physical inputs. Compare every original
// port and the value formerly computed by Core, before and after each edge.
module tb_hall_pipeline;
    reg m=0, rst_n=1, apply=0;
    reg [15:0] n=4;
    reg [7:0] mask=8'h7e;
    reg [2:0] hall=1;
    always #5 m=~m;

    wire [2:0] result[0:1], orig[0:1];
    wire [15:0] seq[0:1], os[0:1];
    wire [1:0] sampled, legal, evt, invalid, change, diff, raw, next_ok;
    wire [1:0] old_sampled, old_legal, old_evt, old_invalid, old_change, old_diff, old_raw;
    integer cycles=0, i, j, k;
    reg [15:0] saved;
    reg [31:0] rand_q = 32'h4ec3a709;
    genvar a;
    for (a=0;a<2;a=a+1) begin : pair
        bldc_hall #(.CFG_PRECHECKED(a)) dut (
            .clk_motor_i(m), .rst_motor_ni(rst_n), .hall_async_i(hall), .cfg_apply_i(apply),
            .filter_ticks_next_i(n), .valid_mask_next_i(mask),
            .hall_state_o(result[a]), .hall_sample_valid_o(sampled[a]),
            .hall_code_valid_o(legal[a]), .hall_update_evt_o(evt[a]), .hall_seq_o(seq[a]),
            .hall_invalid_o(invalid[a]), .hall_change_now_o(change[a]), .cfg_changed_o(diff[a]),
            .candidate_valid_o(raw[a]), .valid_after_edge_o(next_ok[a]));
        bldc_hall_timing3 #(.CFG_PRECHECKED(a)) reference (
            .clk_motor_i(m), .rst_motor_ni(rst_n), .hall_async_i(hall), .cfg_apply_i(apply),
            .filter_ticks_next_i(n), .valid_mask_next_i(mask),
            .hall_state_o(orig[a]), .hall_sample_valid_o(old_sampled[a]),
            .hall_code_valid_o(old_legal[a]), .hall_update_evt_o(old_evt[a]), .hall_seq_o(os[a]),
            .hall_invalid_o(old_invalid[a]), .hall_change_now_o(old_change[a]), .cfg_changed_o(old_diff[a]),
            .candidate_valid_o(old_raw[a]));
        wire old_next_ok = old_change[a] ? old_raw[a] : old_legal[a];
        wire [26:0] observed = {result[a], sampled[a], legal[a], evt[a], seq[a],
                                invalid[a], change[a], diff[a], raw[a], next_ok[a]};
        wire [26:0] expected = {orig[a], old_sampled[a], old_legal[a], old_evt[a], os[a],
                                old_invalid[a], old_change[a], old_diff[a], old_raw[a], old_next_ok};
        task automatic compare_ports;
            if ((^observed) === 1'bx || observed !== expected)
                $fatal(1,"N=%d mask=%h step=%0d prechecked=%d now=%b Timing3=%b",
                        n,mask,cycles,a,observed,expected);
        endtask
        always @(posedge m) begin
            compare_ports();
            #0.001; compare_ports();
        end
    end
    always @(posedge m) cycles=cycles+1;
    // Names for the short waveform. The random sweep runs with dumping off.
    wire [2:0] sync_word = pair[1].dut.hall_sync_q;
    wire [2:0] candidate = pair[1].dut.candidate_q;
    wire [15:0] streak = pair[1].dut.consecutive_q;
    wire candidate_ok = pair[1].dut.candidate_valid_q;
    wire different = pair[1].dut.candidate_changed_q;
    wire match = pair[1].dut.candidate_matches;
    wire ready_n = pair[1].dut.enough_q;
    wire old_publish = old_change[1];
    wire publish = change[1];
    wire pulse = evt[1];
    wire [2:0] code = result[1];
    wire [15:0] number = seq[1];

    task automatic configure(input [15:0] count, input [7:0] bits);
        begin
            n=count; mask=bits; apply=1;
            @(negedge m); apply=0;
        end
    endtask
    task automatic hold_code(input [2:0] value, input integer ticks);
        begin
            hall=value;
            repeat(ticks) @(negedge m);
        end
    endtask
    task automatic expect_publication(input [2:0] value, input integer ticks);
        integer d;
        reg [15:0] before_seq;
        begin
            hall=value;
            before_seq=number;
            // Two synchronization edges, followed by max(1,N) samples.
            for(d=1;d<=ticks+2;d=d+1) begin
                @(negedge m);
                if (pulse !== (d==ticks+2)) $fatal(1,"event edge N=%d d=%0d",n,d);
            end
            if (code!==value || number!==before_seq+16'd1 || legal[1]!==mask[value])
                $fatal(1,"wrong publication N=%d value=%b",n,value);
        end
    endtask

    initial begin
        if ($test$plusargs("dump")) begin
            $dumpfile("hall_pipeline.vcd");
            $dumpvars(0,m,hall,sync_word,candidate,streak,candidate_ok,different,match,
                      ready_n,old_publish,publish,pulse,code,number);
        end
        #1 rst_n=0; repeat(3) @(negedge m); rst_n=1;
        configure(4,8'h7e);
        hold_code(1,9);
        if (number!==1 || code!==1 || !legal[1]) $fatal(1,"baseline");
        // Three 101 samples followed by 001 must not publish a transition.
        hold_code(5,3); hold_code(1,7);
        if (number!==1 || code!==1) $fatal(1,"final mismatch ignored");
        expect_publication(5,4);
        hold_code(5,6);
        if (number!==2 || pulse || different) $fatal(1,"duplicate publication");
        if ($test$plusargs("dump")) $dumpoff;
        // Complete a six-sector sequence and return to the start.
        expect_publication(4,4); expect_publication(6,4);
        expect_publication(2,4); expect_publication(3,4); expect_publication(1,4);
        // Reset in a partially qualified streak.
        hold_code(5,4); #2 rst_n=0; #1;
        if (number!==0 || different!==0 || candidate_ok!==0 || publish!==0)
            $fatal(1,"cache survived reset");
        @(negedge m); rst_n=1; hall=1;
        configure(4,8'h7e); hold_code(1,8);
        hold_code(5,5); // one confirmation short
        if (!publish) $fatal(1,"reconfigure stimulus");
        saved=number;
        hall=1; configure(2,8'h7c);
        if (different || candidate_ok || pulse || sampled[1]) $fatal(1,"stale new mask");
        hold_code(1,7);
        if (code!==1 || legal[1] || number!==saved+16'd1) $fatal(1,"reconfirm same code");
        // Every mask, every 3-bit input and all short-filter paths. Includes
        // unchanged writes (standalone vs prechecked behavior differs).
        for(i=0;i<256;i=i+1) begin
            configure(i%5,i[7:0]);
            for (j=0;j<8;j=j+1) hold_code(j[2:0],8);
            configure(i%5,i[7:0]); hold_code(7,8);
        end
        // Deterministic jitter, back-to-back rearming and resets.
        for(k=0;k<12000;k=k+1) begin
            rand_q={rand_q[30:0],rand_q[31]^rand_q[21]^rand_q[1]^rand_q[0]};
            hall=rand_q[9:7];
            apply=(rand_q[3:0]==1);
            if(apply) begin n={13'b0,rand_q[6:4]}; mask=rand_q[17:10]; end
            rst_n=|rand_q[18:10];
            @(negedge m);
        end
        rst_n=0; apply=0; @(negedge m); rst_n=1; hall=1;
        configure(65535,8'h7e);
        expect_publication(1,65535);
        hold_code(1,6);
        if (streak!==16'hffff || number!==1) $fatal(1,"counter saturation");
        configure(0,8'h7e); hold_code(1,5);
        saved=number;
        for(k=0;k<65536;k=k+1) hold_code(k[0] ? 3'd1 : 3'd5,1);
        hold_code(1,3);
        if (number!==saved || code!==1) $fatal(1,"sequence wrap");
        $display("PASS Hall pipeline cycles=%0d modes=2 masks=256 jitter=12000 max_N=65535 seq_wrap=1",cycles);
        $finish;
    end
    initial begin #2500000; $fatal(1,"Hall watchdog"); end
endmodule
`default_nettype wire
