`timescale 1ns/1ps
`default_nettype none
// Generate ADC_LIMIT read values for the native firmware controller replay.
// Each interval represents one control tick. Idle clocks and quiet frames
// are compressed, except for the intentional 1024-clock watchdog timeout.
module tb_limit_replay;
    reg clk = 0, rst_n = 0, valid = 0, zero = 0, locked = 1, ack = 0;
    reg [11:0] u, v, w;
    wire [11:0] peak;
    wire [1:0] level;
    wire trip, calibrated, bad;
    integer fd, scenario, step;
    always #25 clk = ~clk;

    // Independent copy of the board diagnostic thresholds, in ADC counts.
    bldc_adc_guard #(.HOLD_COUNTS(160), .REDUCE_COUNTS(240), .TRIP_COUNTS(600)) dut (
        .clk_i(clk), .rst_ni(rst_n), .valid_i(valid), .error_i(1'b0),
        .raw_u_i(u), .raw_v_i(v), .raw_w_i(w),
        .zero_i(zero), .locked_i(locked), .ack_i(ack),
        .peak_o(peak), .level_o(level), .trip_o(trip), .bad_o(bad),
        .calibrated_o(calibrated), .ready_o(), .busy_o(), .seq_o(),
        .zero_u_o(), .zero_v_o(), .zero_w_o()
    );

    task automatic tick;
        begin @(posedge clk); #1; end
    endtask
    task automatic frame(input integer du, dv, dw);
        begin
            u = 2052+du; v = 2055+dv; w = 2053+dw;
            valid = 1; tick(); valid = 0;
        end
    endtask
    task automatic interval(input integer du, dv, dw);
        begin
            step = step + 1;
            frame(du,dv,dw);
            if (scenario == 3 && step == 11) begin
                repeat (1024) tick();
                if ({trip,bad,calibrated} !== 3'b110) $fatal(1,"watchdog");
            end
            // Capture a short excursion even after quiet frames arrive.
            frame(0,0,0);
            $fdisplay(fd,"%0d %0d %0d %0d %0d",scenario,step,peak,level,trip);
            ack = 1; tick(); ack = 0;
        end
    endtask

    initial begin
        fd = $fopen("guard.txt","w");
        if (!fd) $fatal(1,"cannot open guard.txt");
        $dumpfile("limit_replay.vcd");
        $dumpvars(0,tb_limit_replay);
        for (scenario = 1; scenario <= 3; scenario = scenario+1) begin
            step = 0; locked = 1; rst_n = 0; tick(); rst_n = 1;
            frame(0,0,0);
            zero = 1; tick(); zero = 0;
            repeat (64) frame(0,0,0);
            if ({calibrated,level,trip} !== 4'b1000) $fatal(1,"zero");
            locked = 0;
            interval(159,-1,1);
            interval(1,-160,0);
            interval(0,0,240);
            if (scenario == 1) begin
                interval(-600,0,0);
            end else begin
                interval(1,0,0);
                interval(0,1,0);
                interval(0,0,1);
                interval(0,0,0);
                interval(0,160,0);
                interval(-599,0,0);
                interval(0,0,0);
                interval(0,0,scenario == 2 ? 600 : 0);
            end
            interval(0,0,0); // ACK and quiet frames cannot clear a trip
        end
        $fclose(fd);
        $display("PASS guard export, synthetic intervals, compressed time");
        $finish;
    end
endmodule
`default_nettype wire
