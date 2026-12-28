`timescale 1ns/1ps
`default_nettype none
// Real sys20 receiver, guard and ICB register slave. No internal forces.
module tb_adc_regs;
    reg clk=0, rst=1, req=0, rd=1;
    reg [31:0] addr=0, data=0;
    reg [3:0] mask=15;
    wire [31:0] rsp;
    wire ready, rvalid, err, cmd, trip, cs, sck;
    reg [2:0] din=0;
    reg [11:0] analog_u=2032,analog_v=2049,analog_w=2065;
    always #25 clk=~clk;
    always @(negedge cs) begin : adc
        integer k;
        reg [11:0] a,b,c;
        din=0;
        for(k=1;k<=16;k=k+1) begin
            @(negedge sck);
            if (k==3) begin a=analog_u; b=analog_v; c=analog_w; end
            if(k>=4 && k<=15) din <= #95 {c[15-k],b[15-k],a[15-k]};
        end
    end
    reg launch=0, phase_fault=0;
    integer slot=0;
    always @(negedge clk) begin
        launch = rst && (slot == 10);
        slot = (slot+1) % 400;
    end
    bldc_regs dut(
        .drive_sync_i(1'b0),.adc_launch_i(launch),.adc_fault_i(phase_fault),.adc_synced_i(!phase_fault),.adc_frame_o(),
        .clk_bus_i(clk),.rst_bus_ni(rst),.rst_bus_link_ni(rst),.link_up_i(1'b1),.irq_i(1'b0),
        .adc_din_i(din),.adc_nsel_o(cs),.adc_sck_o(sck),.adc_trip_o(trip),
        .icb_cmd_valid_i(req),.icb_cmd_ready_o(ready),.icb_cmd_addr_i(addr),
        .icb_cmd_wdata_i(data),.icb_cmd_wmask_i(mask),.icb_cmd_read_i(rd),
        .icb_rsp_valid_o(rvalid),.icb_rsp_ready_i(1'b1),.icb_rsp_rdata_o(rsp),.icb_rsp_err_o(err),
        .cfg_ready_i(1'b1),.cfg_done_i(1'b0),.cfg_result_i(4'd0),
        .cmd_valid_o(cmd),.cmd_ready_i(1'b1),.cmd_done_i(1'b0),.cmd_result_i(4'd0),
        .snap_ready_i(1'b1),.snap_done_i(1'b0),.snap_data_i(82'd0),.stop_ack_i(1'b0));
    task automatic access(input [11:0] off,input read,input [31:0] wrval,input [3:0] sel,input fail);
        begin
            @(negedge clk); req=1;addr=32'h10040000+off; rd=read; data=wrval; mask=sel;
            @(posedge clk); #1;req=0;
            if(ready!==1 || rvalid!==1 || err!==fail || cmd!==0 || trip!==0)
                $fatal(1,"bus mismatch off=%h ready=%b valid=%b err=%b cmd=%b trip=%b",off,ready,rvalid,err,cmd,trip);
        end
    endtask
    task automatic check_read(input [11:0] off, input [31:0] val);
        begin
            access(off,1,0,15,0);
            if (rsp!==val) $fatal(1,"read %h: got %h expected %h",off,rsp,val);
        end
    endtask
    initial begin
        #1 rst=0; #180 rst=1;
        access('h30,0,0,15,1); // START forbidden even via direct CSR
        access('h30,0,0,1,1);
        access('h64,0,1,2,1); // wrong byte
        access('h64,0,3,15,1);
        access('h58,0,0,15,1);
        access('h64,1,0,15,1);
        repeat (2) @(posedge cs);
        repeat (4) @(posedge clk);
        access('h54,1,0,15,0);
        if (rsp[7:0]!==8'he1) $fatal(1,"startup ADC_STAT");
        check_read('h58,2032);
        analog_u=2090;analog_v=2070;analog_w=2010;
        repeat (3) @(posedge cs);
        check_read('h5c,2049); check_read('h60,2065);
        access('h54,1,0,15,0);
        check_read('h58,2090);check_read('h5c,2070);check_read('h60,2010);
        access('h64,0,1,1,0);
        repeat (66) @(posedge cs);
        access('h54,1,0,15,0);
        if (rsp[7:0]!==8'h85) $fatal(1,"zero status");
        check_read('h58,{8'd0,12'd2090,12'd2090});
        analog_v=2052;
        repeat (3) @(posedge cs);
        access('h54,1,0,15,0);
        check_read('h5c,{8'd0,12'd2070,12'd2052});
        check_read('h6c,18);
        check_read('h68,3);
        check_read('h6c,18); // snapshot persists after read-ack
        access('h54,1,0,15,0);check_read('h6c,18); // unarmed LIMIT does not consume the interval
        access('h30,0,0,1,1);
        phase_fault=1; repeat(3) @(negedge clk); phase_fault=0;
        repeat(2) @(posedge cs);
        access('h54,1,0,15,0);
        if (rsp[10:9]!==2'b11 || !rsp[3] || rsp[2]) $fatal(1,"missed sticky sync error");
        access('h64,0,1,1,0);
        repeat(66) @(posedge cs);
        access('h54,1,0,15,0);
        if (rsp[10:9]!==2'b01 || rsp[3] || !rsp[2]) $fatal(1,"failed re-zero");
        $display("PASS ADC_REGS: locked START, masks, coherent snapshot, offsets, unarmed peak retention, sticky sync loss and re-zero");
        $finish;
    end
    initial #4000000 $fatal(1,"timeout");
endmodule
`default_nettype wire
