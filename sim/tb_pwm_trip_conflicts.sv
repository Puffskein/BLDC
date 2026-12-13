`timescale 1ns/1ps
// Independent recovery checks. The clock is driven manually so stopped-clock
// pulses and the two sides of a sampling edge can be exercised without races.
module tb_pwm_trip_conflicts;
    reg clk=0, rst_n=1, brk=0, clr=0, start=0, stop=0, valid=0;
    reg [5:0] phase=6'b00_11_01;
    wire ready, applied, rejected, running, trip, frame;
    wire [2:0] hi,lo;
    integer errors=0;
    bldc_pwm_10khz dut (
        .clk_motor_i(clk),.rst_motor_ni(rst_n),.break_async_i(brk),
        .start_i(start),.stop_i(stop),.clear_trip_i(clr),.cfg_valid_i(valid),
        .rate_code_i(13'd5000),.align_i(2'd0),.ccr_u_i(17'd2500),
        .ccr_v_i(17'd5000),.ccr_w_i(17'd7500),.dead_ticks_i(12'd3),
        .sync_rect_i(1'b0),.phase_cmd_i(phase),.cfg_ready_o(ready),
        .cfg_applied_o(applied),.cfg_rejected_o(rejected),.running_o(running),
        .trip_o(trip),.period_evt_o(frame),.hi_drive_o(hi),.lo_drive_o(lo)
    );
    task tick;
        begin #5; clk=1; #5; clk=0; end
    endtask
    task locked(input integer id);
        begin
            if ({trip,running,hi,lo}!==8'b1000_0000) begin
                $display("FAIL R%0d trip=%b running=%b gates=%b",id,trip,running,{hi,lo});
                errors=errors+1;
            end
        end
    endtask
    task cold;
        begin
            clr=0; start=0; stop=0; valid=0; rst_n=0; tick(); rst_n=1;
            tick(); if (ready!==0) $fatal(1,"early ready");
            tick(); if (ready!==1) $fatal(1,"late ready");
        end
    endtask
    task pulse_break;
        begin
            #1; brk=1; #1; locked(90); brk=0; #21; locked(91);
        end
    endtask
    task clear_once;
        begin
            clr=1; tick(); clr=0;
            if ({trip,running,hi,lo}!==0) $fatal(1,"fresh clear did not leave outputs off");
        end
    endtask
    initial begin
        #1; cold(); clear_once();
        valid=1; start=1; tick(); valid=0; start=0; repeat(4) tick();
        if ({hi,lo}!==6'b001010) $fatal(1,"precondition");
        // R1: a previously high level must not release a later Break.
        clr=1; tick(); pulse_break(); repeat(3) tick(); locked(1);
        // R2: a level raised during the release pipeline is also stale.
        cold(); pulse_break(); tick(); clr=1; repeat(3) tick(); locked(2);
        // R3: ignoring simultaneous START must consume the CLEAR edge too.
        cold(); clr=1; start=1; tick(); locked(30);
        start=0; repeat(2) tick(); locked(3);
        // R4: clear held through reset is not a new command.
        rst_n=0; tick(); rst_n=1; repeat(4) tick(); locked(4);
        // Core holds its internal stop during the first valid recovery edge.
        cold(); stop=1; clear_once(); stop=0; tick();
        valid=1; start=1; tick(); valid=0; start=0;
        repeat(3) tick();
        if ({hi,lo}!==0) $fatal(1,"early old drive");
        phase=6'b11_01_00; tick();
        if ({hi,lo}!==0) $fatal(1,"old target opened on last dead tick");
        repeat(3) tick();
        if ({hi,lo}!==6'b010100) $fatal(1,"wrong new target");
        // Break 1 ps before a sampling edge cancels a pending valid. It is
        // rejected once after release. The first fresh CLEAR remains legal.
        valid=1; #4.999; brk=1; #0.001; clk=1; #1; locked(5);
        if ({ready,applied,rejected}!==0) $fatal(1,"handshake through Break");
        #4; clk=0; brk=0; repeat(2) tick(); clr=1; tick(); clr=0; valid=0;
        if ({trip,applied,rejected,running}!==4'b0010) $fatal(1,"recovery verdict");
        // A completed transaction is still acknowledged if Break arrives
        // 1 ps after acceptance. No output may remain active.
        valid=1; start=1; #5; clk=1; #0.001; brk=1; #1; locked(6);
        if ({applied,rejected}!==2'b10) $fatal(1,"completed transaction lost");
        #3.999; clk=0; brk=0; valid=0; start=0; repeat(2) tick();
        clear_once(); tick();
        if (errors!=0) $fatal(1,"%0d failed rearm scenarios",errors);
        $display("PASS trip: stale CLEAR R1..R4, first fresh recovery, final dead tick and Break +/-1ps");
        $finish;
    end
endmodule
