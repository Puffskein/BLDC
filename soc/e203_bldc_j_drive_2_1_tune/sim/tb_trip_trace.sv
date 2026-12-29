`timescale 1ns/1ps
`default_nettype none
// Independent serial ADC stimulus and read-only ICB checks. No internal forces.
module tb_trip_trace;
    localparam [11:0] T=12'h80, B=12'h94, P=12'ha8;
    reg clk=0, rst=1, req=0, rd=1, link=1, sync=1, launch=0, stop_ack=0;
    reg [31:0] addr=0, data=0;
    reg [2:0] din=0;
    wire [31:0] rsp;
    wire ready, rvalid, err, trip, cs, sck, frame, stop_req;
    integer scenario=0, i;
    always #25 clk=~clk;
    bldc_regs dut(
        .capture_i(48'd0),.drive_sync_i(1'b0),.adc_launch_i(launch),.adc_fault_i(!sync),
        .adc_synced_i(sync),.adc_frame_o(frame),
        .clk_bus_i(clk),.rst_bus_ni(rst),.rst_bus_link_ni(rst),.link_up_i(link),.irq_i(1'b0),
        .adc_din_i(din),.adc_nsel_o(cs),.adc_sck_o(sck),.adc_trip_o(trip),
        .icb_cmd_valid_i(req),.icb_cmd_ready_o(ready),.icb_cmd_addr_i(addr),
        .icb_cmd_wdata_i(data),.icb_cmd_wmask_i(4'hf),.icb_cmd_read_i(rd),
        .icb_rsp_valid_o(rvalid),.icb_rsp_ready_i(1'b1),.icb_rsp_rdata_o(rsp),.icb_rsp_err_o(err),
        .cfg_ready_i(1'b1),.cfg_done_i(1'b0),.cfg_result_i(4'd0),
        .cmd_ready_i(1'b1),.cmd_done_i(1'b0),.cmd_result_i(4'd0),
        .snap_ready_i(1'b1),.snap_done_i(1'b0),.snap_data_i(82'd0),
        .stop_req_o(stop_req),.stop_ack_i(stop_ack));
    wire [11:0] u=dut.au, v=dut.av, w=dut.aw, peak=dut.adc_peak;
    wire [15:0] adc_seq=dut.adc_seq;
    wire [1:0] level=dut.adc_level;
    wire armed=dut.guard_armed, cal=dut.adc_cal, bad=dut.adc_bad;
    wire [31:0] trip_meta=dut.trace_trip_q[31:0], bad_meta=dut.trace_bad_q[31:0];
    wire [15:0] trip_seq=trip_meta[31:16], bad_seq=bad_meta[31:16];
    wire [8:0] trip_mask=trip_meta[8:0], bad_mask=bad_meta[8:0];
    wire [11:0] first_u=dut.trace_trip_q[43:32], first_v=dut.trace_trip_q[67:56],
                first_w=dut.trace_trip_q[91:80], zero_u=dut.trace_trip_q[55:44],
                zero_v=dut.trace_trip_q[79:68], zero_w=dut.trace_trip_q[103:92];
    wire [11:0] max_u=dut.trace_max_q[43:32],max_v=dut.trace_max_q[67:56],
                max_w=dut.trace_max_q[91:80], best=dut.trace_best_q;
    wire post=dut.trace_bad_q[121];
    task automatic check(input logic ok, input string why);
        if (ok!==1'b1) $fatal(1,"case %0d t=%0t %s rsp=%h trip=%h bad=%h",scenario,$time,why,rsp,trip_meta,bad_meta);
    endtask
    task automatic access(input [11:0] off,input r,input [31:0] val,input reject);
        @(negedge clk); req=1;addr=32'h10040000+off;rd=r;data=val;
        @(posedge clk);check(ready,"busy"); #1;req=0;
        check(rvalid && err==reject,"ICB decode");
    endtask
    task automatic verify(input [11:0] off,input [31:0] val);
        access(off,1,0,0);
        if (rsp!==val) $fatal(1,"case %0d off=%h rsp=%h expected=%h",scenario,off,rsp,val);
    endtask
    task automatic sample(input [11:0] a,b,c,input prefix);
        integer k;
        begin
            @(negedge clk); launch=1; din={2'b0,prefix};
            @(negedge clk); launch=0;
            for(k=1;k<=16;k=k+1) begin
                @(negedge sck);
                if(k>=4 && k<=15) din <= #95 {c[15-k],b[15-k],a[15-k]};
                else din <= #95 0;
            end
            @(posedge frame); repeat(3) @(negedge clk);
            check(u==a && v==b && w==c,"serial input mismatch");
        end
    endtask
    task automatic init;
        begin
            rst=0; link=1; sync=1; stop_ack=0;
            repeat(4) @(negedge clk); rst=1;
            verify(T,0);verify(B,0);verify(P,0);
            sample(2052,2053,2054,0);access('h64,0,1,0);
            repeat(65) sample(2052,2053,2054,0);
            access('h78,0,1,0);check(armed && cal && !trip && adc_seq==66,"arm");
        end
    endtask
    task automatic stop;
        begin
            access('h38,0,1,0);check(stop_req,"stop");
            @(negedge clk);stop_ack=1;@(negedge clk);stop_ack=0;
            repeat(3) @(negedge clk);check(!armed,"still armed");
        end
    endtask
    initial begin
        $dumpfile("trip_trace.vcd");
        $dumpvars(0,scenario,armed,trip,cal,bad,frame,adc_seq,u,v,w,peak,level,trip_seq,trip_mask,
            first_u,first_v,first_w,zero_u,zero_v,zero_w,bad_seq,bad_mask,post,best,max_u,max_v,max_w);
        #1;scenario=1;init();
        for(i=T;i<=P+16;i=i+4) access(i,0,32'hdeadbeef,1);
        access(T+1,1,0,1);access(P+20,1,0,1);
        sample(2415,1807,2057,0);
        check(!trip && level==2 && best==363,"363 is REDUCE");
        verify(P,{16'd67,16'he000});verify(P+4,{8'd0,12'd2052,12'd2415});
        verify('h68,32'h016b000a);check(peak==0 && best==363,"peak consumed");
        sample(2052,2416,2054,0);verify(P,{16'd67,16'he000}); // tie
        sample(2052,2053,1455,0);check(!trip && level==2 && best==599,"599");
        sample(2055,1453,2061,0);check(trip && cal && !bad,"600");
        verify(T,{16'd70,16'he001});verify(P,{16'd70,16'he001});verify(B,0);
        stop();sample(2800,2053,2054,0);
        check(peak==748 && best==600,"live/frozen peaks");
        sample(2052,2053,4095,0);sample(123,234,345,1);
        verify(B,{16'd72,16'he004});verify(B+12,{8'd0,12'd2054,12'd4095});verify(B+16,32'h20000);
        verify(T+4,{8'd0,12'd2052,12'd2055});verify(T+8,{8'd0,12'd2053,12'd1453});
        verify(T+12,{8'd0,12'd2054,12'd2061});verify(T+16,0);
        verify(P+8,{8'd0,12'd2053,12'd1453});
        check(!cal && bad && trip,"bad retention");
        $display("PASS 363 REDUCE, 599 REDUCE, 600 TRIP, distinct offsets, ACK, tie, post-trip 748, rail POST=1, read-only banks");
        scenario=2;init();
        sample(2052,2053,1691,0);sample(0,2000,3000,1);
        verify(T,{16'd68,16'he006});verify(B,{16'd68,16'he006});verify(B+16,0);
        verify(P,{16'd67,16'he000});verify(P+12,{8'd0,12'd2054,12'd1691});
        $display("PASS missing prefix + rail concurrent MASK=6, invalid excluded, peak 363, POST=0");
        scenario=3;init();repeat(1027) @(posedge clk);
        verify(T,{16'd66,16'ha008});verify(B,{16'd66,16'ha008});verify(T+4,{8'd0,12'd2052,12'd0});
        verify(P,0);check(trip && !cal && bad,"stale");
        $display("PASS stale without completed frame, no fabricated current");
        scenario=4;init();@(negedge clk); link=0;sync=0;repeat(3) @(posedge clk);
        verify(T,{16'd66,16'ha030});verify(B,{16'd66,16'ha030});
        access('h54,1,0,1);verify(T+8,{8'd0,12'd2053,12'd0});
        $display("PASS link loss and sync loss, concurrent MASK=48 and read during link failure");
        scenario=5;init();sample(2415,2053,2054,0);verify('h68,32'h016b000a);
        sample(2052,2053,2054,0);stop();verify(P,{16'd67,16'he000});
        access('h78,0,1,0);check(armed,"rearm");
        // Like the fault records, the new window is published one sys20
        // cycle after its event. UART only reads the stopped window.
        @(posedge clk);verify(P,0);
        sample(2052,2053,2054,0);verify(P,{16'd69,16'he000});
        $display("PASS STOP retains data, new ARM opens a fresh peak window; zero magnitude recorded");
        $finish;
    end
    initial #8000000 $fatal(1,"timeout");
endmodule
`default_nettype wire
