`timescale 1ns/1ps
`default_nettype none
// Real ADC scheduler and serial reader. Vary the phase of sys20 in a
// separate run. Change Hall and bridge commands between hold and EOC.
module tb_capture;
    reg m=0, b=0, rst_n=1, run=0, period=0, fault=0, drop=0, late=0;
    reg [20:0] hall=0;
    reg [2:0] hi=0, lo=0;
    reg permit=0;
    integer phase;
    always #5 m=~m;
    initial begin
        if (!$value$plusargs("phase=%d",phase)) phase=0;
        #(5+phase);
        forever #25 b=~b;
    end
    wire trigger,sync_fault,synced,watchdog,cs,sck,frame,miss,err;
    wire [47:0] capture;
    wire capture_valid=capture[45];
    wire [2:0] slot=capture[44:42];
    wire [13:0] ticks=capture[41:28];
    wire captured_permission=capture[26];
    wire [2:0] captured_lo=capture[25:23], captured_hi=capture[22:20];
    wire [2:0] captured_hall=capture[18:16];
    wire [15:0] captured_seq=capture[15:0];
    bldc_adc_sync sched (
        .clk_motor_i(m),.rst_motor_ni(rst_n),.run_i(run),.period_i(period),
        .clk_bus_i(b),.rst_bus_ni(rst_n),.frame_i(frame),
        .trigger_o(trigger),.fault_o(sync_fault),.synced_o(synced),.motor_trip_o(watchdog));
    bldc_ads7866 #(.SYNC_TRIGGER(1)) reader (
        .clk_i(b),.rst_ni(rst_n),.din_i(3'b0),.nsel_o(cs),.sck_o(sck),
        .trigger_i(trigger),.miss_o(miss),.valid_o(frame),.error_o(err),
        .raw_u_o(),.raw_v_o(),.raw_w_o());
    integer falls;
    // Faults affect only the diagnostic connection. Dropping the entire
    // burst or one early pulse cannot disturb ADC cadence or the guard.
    wire observed_sck = sck && !drop && !(late && falls==1);
    bldc_capture observer (
        .clk_motor_i(m),.rst_motor_ni(rst_n),.run_i(run),.period_i(period),
        .hall_i(hall),.hi_i(hi),.lo_i(lo),.permit_i(permit),
        .clk_bus_i(b),.rst_bus_ni(rst_n),.cs_i(cs),.sck_i(observed_sck),
        .frame_i(frame),.fault_i(sync_fault || fault),.capture_o(capture));
    integer completed, expected_tick, expected_slot;
    reg [4:0] slots;
    reg [20:0] sampled_hall;
    time origin=0;
    always @(posedge run or posedge period) origin=$time;
    always @(negedge cs) if (rst_n) falls=0;
    always @(negedge sck) if (rst_n && !cs) begin
        falls=falls+1;
        if (falls==3) begin
            expected_tick=(($time-origin)/10+2)%10000;
            expected_slot=expected_tick/2000;
            sampled_hall={1'b1,1'b1,3'b101,16'hfffc+completed[15:0]};
            hall=sampled_hall;
            hi=run ? 3'b010 : 0;
            lo=run ? 3'b001 : 0;
            permit=run;
            // A later update must not contaminate the sampled context.
            #80;
            hall=21'h0_1234;
            hi=0;
            lo=0;
            permit=0;
        end
    end
    always @(posedge b) if (rst_n) begin
        if (watchdog || miss || sync_fault || err) $fatal(1,"schedule changed");
        if (frame && !run) begin
            if (capture[45] !== 1 || capture[27:20] !== 0) $fatal(1,"bad idle context");
        end else if (frame) begin
            if (drop || late || fault) begin
                if (capture !== 48'd0) $fatal(1,"orphan, late or faulted capture");
            end else begin
                if (capture !== {1'b0,sampled_hall[20],1'b1,expected_slot[2:0],
                                 expected_tick[13:0],1'b1,1'b1,3'b001,3'b010,sampled_hall[19:0]})
                    $fatal(1,"context mismatch %h tick=%0d slot=%0d frame=%0d",
                           capture,expected_tick,expected_slot,completed);
                slots[expected_slot]=1;
            end
            completed=completed+1;
        end else if (capture !== 0) $fatal(1,"context valid outside frame");
    end
    initial begin
        @(posedge run);
        @(posedge m);
        while (run) begin
            repeat(9999) @(posedge m);
            period<=1;
            @(posedge m);
            period<=0;
        end
    end
    initial begin
        if ($test$plusargs("wave")) begin
            $dumpfile("capture.vcd");
            $dumpvars(0,run,period,cs,sck,observed_sck,frame,hall,hi,lo,permit,
                      drop,late,fault,capture,observer.copy_q,observer.token_q,
                      capture_valid,slot,ticks,captured_permission,captured_lo,
                      captured_hi,captured_hall,captured_seq);
        end
        completed=0;
        slots=0;
        #2 rst_n=0;
        repeat(10) @(negedge b);
        rst_n=1;
        repeat(2) @(negedge frame);
        repeat(17) @(posedge m);
        run<=1;
        wait(completed==6);
        if (slots !== 5'b11111) $fatal(1,"missing carrier slot");
        @(negedge b); drop=1;
        wait(completed==7);
        @(negedge b); drop=0;
        wait(completed==8);
        @(negedge b); late=1;
        wait(completed==9);
        @(negedge b); late=0;
        wait(completed==10);
        @(negedge b); fault=1;
        wait(completed==11);
        @(negedge b); fault=0;
        wait(completed==13);
        @(negedge b);
        $display("PASS capture phase=%0d 5 slots, Hall wrap, updated pins, missing/late/fault invalid, recovery",phase);
        $finish;
    end
    initial #400000 $fatal(1,"timeout");
endmodule
`default_nettype wire
