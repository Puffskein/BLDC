`timescale 1ns/1ps
module tb_clock;
    reg clk50=0, reset_n=0;
    wire motorclk, sysclk, rtcclk, ready;
    integer sys_cycles=0, previous_rise, i;
    always #10 clk50=~clk50;
    always @(posedge sysclk) sys_cycles <= sys_cycles+1;
    clk_unit dut(.clkin(clk50), .reset(reset_n), .clkout_system(sysclk), .clkout_motor(motorclk),
                 .clkout_rtc(rtcclk), .lock(ready));

    realtime stamp;
    task check_qualification;
        begin
            #1999000;
            if (ready !== 0) $fatal(1,"Lock released before 2 ms qualification");
            #2000;
            if (ready !== 1) $fatal(1,"Lock failed to release after qualification");
            @(posedge motorclk); stamp = $realtime;
            repeat (100) @(posedge motorclk);
            if ($realtime - stamp != 1000.0) $fatal(1, "Motor cycle != 10 ns");
            @(posedge sysclk); stamp = $realtime;
            repeat (20) @(posedge sysclk);
            if ($realtime - stamp < 999.9 || $realtime - stamp > 1000.1)
                $fatal(1, "System clock != 20 MHz");
        end
    endtask

    initial begin
        #100;
        if (ready !== 0 || rtcclk !== 0) $fatal(1,"Power/reset defaults");
        reset_n=1;
        check_qualification();
        @(posedge rtcclk); #1; previous_rise=sys_cycles;
        for (i=0; i<4; i=i+1) begin
            @(posedge rtcclk); #1;
            if (sys_cycles-previous_rise != 512) $fatal(1,"RTC divide ratio");
            previous_rise=sys_cycles;
        end

        // Glitch shorter than one 50 MHz cycle must still assert reset.
        #3; dut.pll.inhibit_lock=1; #1;
        if (ready !== 0 || rtcclk !== 0) $fatal(1,"Loss of lock did not assert reset");
        #7; dut.pll.inhibit_lock=0;
        check_qualification();

        #3; reset_n=0; #1;
        if (ready !== 0 || rtcclk !== 0) $fatal(1,"External reset did not assert");
        #50; reset_n=1;
        check_qualification();
        $display("PASS: primer25k clock control: 20/100 MHz, power-up, >=2ms lock, /512 RTC, lock loss, reset");
        $display("NOTE: ideal PLL fixture only; vendor PLL/PnR/board checks still required.");
        $finish;
    end
    initial begin #10000000; $fatal(1,"Clock test timeout"); end
endmodule
