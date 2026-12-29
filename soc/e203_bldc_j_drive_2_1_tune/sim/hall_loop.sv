// Simulation only. Expose the J-DRIVE board19 wrapper and passive probes.
// PLLA is the project's ideal test model with clocks supplied by the C++ bench.
`timescale 1ns/1ps
`define TOPSS board.u_soc.e203_soc_ins.u_e203_subsys_top.u_e203_subsys_main
`define IPSS `TOPSS.u_e203_subsys_perips.u_bldc
`define MOTORSS `IPSS.u_core
module hall_loop(
    input wire clk50, sys20, motor100, rst, rx, brk,
    input wire [2:0] hall_pad, adc_din,
    output wire nsel, sck,
    output wire tx, oe, running, phase_ok, speed_ok, irq, frame, applied, raw,
    output wire [2:0] hall, hi, lo, hp, lp,
    output wire [3:0] fault,
    output wire [5:0] phase,
    output wire [15:0] seq,
    output wire [31:0] ticks, test_stat,
    output wire [31:0] replay_state, replay_fault, sim_ccr, limited_ticks,
    output wire [31:0] guard_stat, interval_word,
    output wire [1:0] startup_level,
    output wire [7:0] tune_hold,
    output wire [8:0] tune_reduce,
    output wire adc_ack, adc_frame, adc_trip, motor_trip,
    output wire [16:0] ccr, ccr_v, ccr_w
);

    e203_primer25k_top board (
        .clk50(clk50),.reset_btn(rst),.uart_rx(rx),.uart_tx(tx),.break_btn(brk),
        .hall_pad_i(hall_pad),.hin_pad(hp),.lin_pad(lp),.adc_din_i(adc_din),
        .adc_nsel_o(nsel),.adc_sck_o(sck));
    // Passive reads only. The UART runner resolves the 'shadow' symbol in the
    // exact firmware ELF and defines SHADOW_WORD as a DTCM word index.
    `define DTCMSS `TOPSS.u_e203_cpu_top.u_e203_srams.u_e203_dtcm_ram.u_e203_dtcm_gnrl_ram.u_sirv_sim_ram_dtcm
    `define READSS(i) {`DTCMSS.mem_r_D[`SHADOW_WORD+i], `DTCMSS.mem_r_C[`SHADOW_WORD+i], `DTCMSS.mem_r_B[`SHADOW_WORD+i], `DTCMSS.mem_r_A[`SHADOW_WORD+i]}
    assign replay_state=`READSS(0);
    assign replay_fault=`READSS(1);
    assign sim_ccr=`READSS(6);
    assign limited_ticks=`READSS(14);
    assign test_stat=`IPSS.u_regs.test_stat;
    assign guard_stat=`IPSS.u_regs.guard_stat;
    // Passive observation of the value consumed by the CPU at adc_ack.
    assign startup_level=`IPSS.u_regs.startup_level;
    assign tune_hold=`IPSS.u_regs.tune_hold_q;
    assign tune_reduce=`IPSS.u_regs.tune_reduce_q;
    assign interval_word=`IPSS.u_regs.rd;
    assign adc_ack=`IPSS.u_regs.take_interval;
    assign adc_frame=`IPSS.adc_frame;
    assign adc_trip=`IPSS.adc_trip;
    assign motor_trip=`IPSS.adc_motor_trip;
    assign oe=board.pad_oe;
    assign hi=board.hi_on;
    assign lo=board.lo_on;
    assign hall=`MOTORSS.hall;
    assign seq=`MOTORSS.seq;
    assign phase=`MOTORSS.phase_q;
    assign phase_ok=`MOTORSS.phase_valid_q;
    assign speed_ok=`MOTORSS.speed_valid;
    assign ticks=`MOTORSS.ticks;
    assign irq=`IPSS.irq_o;
    assign running=`MOTORSS.running;
    assign frame=`MOTORSS.period_evt;
    assign applied=`MOTORSS.pwm_applied;
    assign raw=`MOTORSS.u_pwm.pwm_raw_o[0];
    assign ccr=`MOTORSS.u_pwm.compare.ccr_u_q;
    assign ccr_v=`MOTORSS.u_pwm.compare.ccr_v_q;
    assign ccr_w=`MOTORSS.u_pwm.compare.ccr_w_q;
    assign fault=`MOTORSS.fault_q;
endmodule
