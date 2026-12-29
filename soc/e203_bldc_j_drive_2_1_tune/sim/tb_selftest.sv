`timescale 1ns/1ps
`default_nettype none
// Command and observe the synthesizable self-test over O13. The only other
// stimulus is the independent serial ADC. No CPU, power stage, or pad model.
module tb_selftest;
    localparam [11:0] CMD=12'h30, ADC_STAT=12'h54, ADC_U=12'h58, ADC_V=12'h5c,
        ADC_W=12'h60, ADC_ZERO=12'h64, ADC_PEAK=12'h6c, CTRL=12'h70, STAT=12'h74;
    localparam [31:0] IDLE=32'hb1600040, PASS=32'hb16f247a;

    reg clk=0, rst_n=1, req=0, rd=0, rsp_ready=1;
    reg [31:0] addr=0, wdata=0;
    reg [3:0] mask=15;
    wire ready, rsp_valid, err, cmd, cfg, stop_req, snap, live_trip, live_frame, cs, sck;
    wire [31:0] rsp;
    always #25 clk=~clk;

    // Keep the physical ADC path silent at first, then send distinct U/V/W
    // samples to it every 20 us. Raw and offset fields must never mix domains.
    reg adc_on=0, launch=0;
    reg [2:0] din=0;
    reg [11:0] live_v=2050;
    integer slot=0;
    always @(negedge clk) begin
        launch = adc_on && slot==0;
        slot = adc_on ? (slot+1)%400 : 0;
    end
    always @(negedge cs) begin : serial_adc
        integer k;
        reg [35:0] sample;
        din=0;
        for(k=1;k<=16;k=k+1) begin
            @(negedge sck);
            if(k==3) sample={12'd2060,live_v,12'd2040};
            if(k>=4 && k<=15) din <= #95 {sample[39-k],sample[27-k],sample[15-k]};
        end
    end
    bldc_regs dut (
        .clk_bus_i(clk),.rst_bus_ni(rst_n),.rst_bus_link_ni(rst_n),.link_up_i(1'b1),.irq_i(1'b0),
        .capture_i(48'd0),.drive_sync_i(1'b0),.adc_launch_i(launch),.adc_fault_i(1'b0),.adc_synced_i(adc_on),.adc_frame_o(live_frame),
        .adc_din_i(din),.adc_nsel_o(cs),.adc_sck_o(sck),.adc_trip_o(live_trip),
        .icb_cmd_valid_i(req),.icb_cmd_ready_o(ready),.icb_cmd_addr_i(addr),
        .icb_cmd_wdata_i(wdata),.icb_cmd_wmask_i(mask),.icb_cmd_read_i(rd),
        .icb_rsp_valid_o(rsp_valid),.icb_rsp_ready_i(rsp_ready),.icb_rsp_rdata_o(rsp),.icb_rsp_err_o(err),
        .cfg_valid_o(cfg),.cfg_ready_i(1'b1),.cfg_done_i(1'b0),.cfg_result_i(4'd0),
        .cmd_valid_o(cmd),.cmd_ready_i(1'b1),.cmd_done_i(1'b0),.cmd_result_i(4'd0),
        .snap_valid_o(snap),.snap_ready_i(1'b1),.snap_done_i(1'b0),.snap_data_i(82'd0),
        .stop_req_o(stop_req),.stop_ack_i(1'b0));

    // Aliases for GTKWave. Sample the actual guard instance, including its
    // inputs, rather than decoding the packed result to check itself.
    wire [31:0] test_stat=dut.test_stat;
    wire [2:0] state=dut.u_selftest.state_q, step=dut.u_selftest.step_q;
    wire busy=test_stat[0], done=test_stat[1], fail=test_stat[2], pwm_locked=test_stat[6];
    wire [11:0] actions=test_stat[19:8];
    wire zero_start=dut.u_selftest.u_guard.zero_i, sample_valid=dut.u_selftest.u_guard.valid_i;
    wire calibrated=dut.u_selftest.u_guard.calibrated_o, ack=dut.u_selftest.u_guard.ack_i;
    wire [11:0] raw_u=dut.u_selftest.u_guard.raw_u_i, raw_v=dut.u_selftest.u_guard.raw_v_i,
                raw_w=dut.u_selftest.u_guard.raw_w_i, peak=dut.u_selftest.u_guard.peak_o;
    wire [1:0] level=dut.u_selftest.u_guard.level_o;
    wire test_trip=dut.u_selftest.u_guard.trip_o;
    wire live_cal=dut.adc_cal;
    wire [11:0] live_peak=dut.adc_peak;
    wire capture=state==5;
    always @(posedge clk) if (rst_n) begin
        if ({cfg,cmd,snap,stop_req,live_trip,pwm_locked} !== 6'b000001)
            $fatal(1,"BIST escaped into live path or lost lock");
    end

    // Response owner always accepts the previous transfer except in the
    // explicit backpressure case. Hold requests through the handshake.
    task automatic access(input [11:0] off, input read, input [31:0] value,
                          input [3:0] sel, input reject);
        begin
            @(negedge clk); req=1; rd=read; addr=32'h10040000+off; wdata=value; mask=sel;
            @(posedge clk);
            while(ready!==1) @(posedge clk);
            #1; req=0;
            if (rsp_valid!==1 || err!==reject || ((!read || reject) && rsp!==0))
                $fatal(1,"ICB access off=%h read=%b data=%h mask=%h err=%b rsp=%h",off,read,value,sel,err,rsp);
        end
    endtask
    task automatic check_read(input [11:0] off, input [31:0] value);
        begin
            access(off,1,0,15,0);
            if(rsp!==value) $fatal(1,"ICB %h got %h expected %h",off,rsp,value);
        end
    endtask
    task automatic clear_test;
        begin
            access(CTRL,0,0,15,0);
            repeat(2) @(posedge clk);
            check_read(STAT,IDLE);
            if(test_trip!==0 || calibrated!==0) $fatal(1,"test guard not reset");
        end
    endtask
    task automatic check_live;
        begin
            access(ADC_STAT,1,0,15,0);
            if(rsp[15:0]!==16'h0285) $fatal(1,"live ADC status %h",rsp);
            check_read(ADC_U,{8'd0,12'd2040,12'd2040});
            check_read(ADC_V,{8'd0,12'd2050,12'd2033});
            check_read(ADC_W,{8'd0,12'd2060,12'd2060});
            check_read(ADC_PEAK,17);
        end
    endtask

    // Scoreboard runs independently of the six built-in comparisons.
    integer n=0, quiet=0, live_count=0;
    reg audit=0;
    reg [11:0] eu,ev,ew,mag,su,sv,sw;
    reg [1:0] action;
    always @(posedge clk) if(audit) begin
        if(live_frame) live_count=live_count+1;
        if(sample_valid && dut.u_selftest.u_guard.busy_o) begin
            if({raw_u,raw_v,raw_w}!=={3{12'd2048}}) $fatal(1,"injected zero");
            quiet=quiet+1;
        end
        if(state==4) begin
            if(sample_valid!==1 || dut.u_selftest.u_guard.locked_i!==0)
                $fatal(1,"invalid test frame");
            su=raw_u; sv=raw_v; sw=raw_w;
        end
        if(capture) begin
            eu=2048; ev=2048; ew=2048; mag=0; action=0;
            case(n)
                0: begin eu=2207; mag=159; end
                1: begin ev=1888; mag=160; action=1; end
                2: begin ew=2288; mag=240; action=2; end
                3: begin end
                4: begin eu=1448; mag=600; action=3; end
                5: action=3;
                default: $fatal(1,"extra decision");
            endcase
            if(step!==n[2:0] || quiet!=64 || calibrated!==1 || busy!==1 ||
               {su,sv,sw,peak,level,test_trip}!=={eu,ev,ew,mag,action,(n>=4)})
                $fatal(1,"step %0d zero_frames=%0d raw=%0d/%0d/%0d peak=%0d level=%0d trip=%b",
                    n,quiet,su,sv,sw,peak,level,test_trip);
            $display("t=%0.3f us step=%0d raw=%0d/%0d/%0d peak=%0d level=%0d test_trip=%b",
                     $realtime/1000.0,n,su,sv,sw,peak,level,test_trip);
            n=n+1;
        end
    end

    reg [31:0] stalled;
    integer i;
    initial begin
        #1 rst_n=0; #180 rst_n=1;
        check_read(STAT,IDLE);
        access(CTRL,1,0,15,1);
        access(STAT,0,1,15,1);
        access(CTRL,0,32'h10001,15,1);
        access(CTRL+2,0,1,15,1);
        for(i=0;i<15;i=i+1) access(CTRL,0,1,i[3:0],1);
        access(CMD,0,0,15,1);
        check_read(STAT,IDLE);
        access(CTRL,0,1,15,0);
        access(CTRL,0,1,15,1);
        access(CTRL,0,0,1,1);
        access(CMD,0,0,1,1);
        access(STAT,1,0,15,0);
        if(rsp[2:0]!==3'b001) $fatal(1,"busy expected");
        clear_test();
        $display("PASS decode/masks, duplicate start, interrupted run, START rejected");

        // No ADC or Hall signal required. Stall a busy read until the test
        // completes. The held result must not follow the changing status.
        access(CTRL,0,1,15,0);
        access(STAT,1,0,15,0);
        stalled=rsp;
        rsp_ready=0;
        if(stalled[2:0]!==3'b001) $fatal(1,"not busy");
        repeat(128) begin
            @(posedge clk);
            if(ready!==0 || rsp_valid!==1 || err!==0 || rsp!==stalled)
                $fatal(1,"unstable stalled ICB response");
        end
        @(negedge clk); rsp_ready=1;
        check_read(STAT,PASS);
        access(CTRL,0,1,15,1);
        access(CMD,0,0,15,1);
        repeat(1200) @(posedge clk); // longer than the guard watchdog
        check_read(STAT,PASS);
        access(ADC_STAT,1,0,15,0);
        if(rsp!==32'h000000e0) $fatal(1,"test affected offline ADC %h",rsp);
        clear_test();
        $display("PASS no live ADC, stalled response, retained trip, explicit clear");

        // Negative case only. Corrupt the HOLD vector for one private frame.
        // Require ERROR and the measured action (0), not a canned pass word.
        access(CTRL,0,1,15,0);
        wait(state==4 && step==1);
        @(negedge clk);
        force dut.u_selftest.raw_v=12'd2048;
        @(posedge clk); #1;
        release dut.u_selftest.raw_v;
        wait(done);
        check_read(STAT,32'hb16f207e);
        clear_test();
        $display("PASS deliberate HOLD corruption reported as B16F207E");

        // Prepare a real, independent digital ADC offset and a nonzero peak.
        adc_on=1;
        repeat(2) @(posedge cs);
        repeat(3) @(posedge clk);
        access(ADC_ZERO,0,1,15,0);
        repeat(66) @(posedge cs);
        live_v=2033;
        repeat(2) @(posedge cs);
        repeat(3) @(posedge clk);
        check_live();

        // Capture just the last run, with an actual serial conversion ending
        // during the final test. The trace has absolute simulation timestamps.
        @(negedge cs);
        repeat(14) @(negedge sck);
        $dumpfile("selftest.vcd");
        $dumpvars(0,clk,busy,zero_start,calibrated,sample_valid,state,step,
                  raw_u,raw_v,raw_w,peak,level,capture,ack,test_trip,done,fail,
                  actions,test_stat,pwm_locked,live_frame,live_cal,live_trip,
                  live_peak,req,ready,rd,addr,wdata,rsp_valid,rsp,err);
        audit=1;
        check_read(STAT,IDLE);
        access(CTRL,0,1,15,0);
        access(CMD,0,0,15,1);
        repeat(96) @(posedge clk);
        check_read(STAT,PASS);
        if(n!=6 || live_count!=1) $fatal(1,"decisions=%0d overlapping frames=%0d",n,live_count);
        audit=0;
        check_live();
        clear_test();
        check_live();
        $display("PASS SELFTEST: 64 zero frames, 6 decisions, status B16F247A, private reset and live ADC isolation");
        $finish;
    end
    initial #3000000 $fatal(1,"timeout");
endmodule
`default_nettype wire
