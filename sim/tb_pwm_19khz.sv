`timescale 1ns/1ps
// Sample each stable slot on the falling edge of an ideal 100 MHz clock.
module tb_pwm_19khz;
    reg clk = 0, rst_n = 0, run = 0, apply = 0;
    reg [15:0] psc = 0, arr = 0;
    reg [1:0] mode = 0;
    reg [16:0] u = 0, v = 0, w = 0;
    wire [2:0] raw, hi, lo;
    wire period_evt;
    always #5 clk = !clk;
    bldc_timer_pwm_harness dut(
        .clk_motor_i(clk), .rst_motor_ni(rst_n), .run_i(run), .stop_i(1'b0),
        .cfg_apply_i(apply), .psc_next_i(psc), .arr_next_i(arr), .align_next_i(mode),
        .ccr_u_next_i(u), .ccr_v_next_i(v), .ccr_w_next_i(w),
        .sync_rect_next_i(1'b1), .phase_cmd_i(6'b01_01_01),
        .pwm_raw_o(raw), .hi_req_o(hi), .lo_req_o(lo), .period_evt_o(period_evt)
    );

    function automatic bit expected(input integer slot, length, compare_value);
        case (mode)
          0: expected = slot < compare_value;
          1: expected = slot >= length - compare_value;
          2: expected = slot < compare_value || slot >= length - compare_value;
          default: expected = 0;
        endcase
    endfunction

    task automatic measure(input integer align_value, prescaler, reload, period_clocks,
                              compare_u, compare_v, compare_w);
        integer frame, tick, slot, nslots, high_u, high_v, high_w;
        reg [2:0] wanted;
        begin
            @(negedge clk); run = 0; rst_n = 0;
            @(negedge clk); rst_n = 1; apply = 1; run = 1;
            mode = align_value; psc = prescaler; arr = reload;
            u = compare_u; v = compare_v; w = compare_w;
            @(negedge clk); apply = 0;
            nslots = period_clocks / (prescaler + 1);
            for (frame = 0; frame < 3; frame = frame + 1) begin
                high_u = 0; high_v = 0; high_w = 0;
                for (tick = 0; tick < period_clocks; tick = tick + 1) begin
                    slot = tick / (prescaler + 1);
                    wanted = {expected(slot,nslots,compare_w), expected(slot,nslots,compare_v),
                              expected(slot,nslots,compare_u)};
                    if (raw !== wanted || hi !== wanted || lo !== ~wanted)
                        $fatal(1, "wave mismatch mode=%0d frame=%0d tick=%0d",mode,frame,tick);
                    high_u += raw[0]; high_v += raw[1]; high_w += raw[2];
                    @(negedge clk);
                    if (period_evt !== (tick == period_clocks - 1))
                        $fatal(1, "period mismatch mode=%0d tick=%0d",mode,tick);
                end
                $display("mode=%0d PSC=%0d ARR=%0d frame=%0d period_ticks=%0d high_ticks_UVW=%0d,%0d,%0d",
                         mode,psc,arr,frame+1,period_clocks,high_u,high_v,high_w);
            end
        end
    endtask

    initial begin
        if ($test$plusargs("wave")) begin
            $dumpfile("pwm_19khz.vcd");
            $dumpvars(0, mode, psc, apply, raw, hi, lo, period_evt);
        end
        measure(0,0,5262,5263,1316,2632,3947);
        measure(1,0,5262,5263,1316,2632,3947);
        measure(2,0,2632,5264,658,1316,1974);
        measure(0,1,2631,5264,658,1316,1974);
        $display("PASS: 19 kHz profiles, 12 complete PWM frames");
        $finish;
    end
endmodule
