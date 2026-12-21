// Passive reference on the same motor inputs, with the original H sources.
// The DUT alone drives ICB. A disagreement in handshake, state, or pins fails.
bldc_core_ref #(.DT_W(12),.MIN_DEAD_TICKS(3),
    .LINK_RESET_SYNCED(1),.CMD_PRECHECKED(1),
    .PHASE_TIMEOUT_TICKS(10000),.TIMEOUT_TICKS(100000000)) ref_h (
    .clk_motor_i(m),.rst_motor_ni(dut.rst_m_n),.safe_async_ni(safe),
    .hall_async_i(hall),.break_async_i(trip_wire),
    .cfg_valid_i(dut.m_cfg_valid),.cfg_data_i(dut.m_cfg_data),
    .cmd_valid_i(dut.m_cmd_valid),.cmd_opcode_i(dut.m_cmd_opcode),
    .cmd_arg_i({7'b0,dut.m_cmd_arg}),.stop_req_i(dut.m_stop_req),
    .snap_valid_i(dut.m_snap_valid)
);

`define BANKS(P) {P.rate_q,P.skip_q,P.arr_q,P.align_q,P.dead_q,P.sync_rect_q, \
                   P.compare.ccr_u_q,P.compare.ccr_v_q,P.compare.ccr_w_q,P.compare.sync_rect_q}
`define OBS(C) {C.cfg_ready_o,C.cfg_done_o,C.cfg_result_o,C.cmd_ready_o,C.cmd_done_o,C.cmd_result_o, \
                C.stop_ack_o,C.snap_ready_o,C.snap_done_o,C.snap_data_o,C.irq_motor_o,C.hi_on_o,C.lo_on_o, \
                C.hall,C.hall_update,C.valid_after_edge,C.hall_fault,C.seq,C.phase_q,C.phase_valid_q,C.fault_q,C.pending_q,C.running,C.offer_cfg,C.cancel_cfg, \
                C.u_pwm.cfg_ready_o,C.u_pwm.cfg_applied_o,C.u_pwm.cfg_rejected_o,C.u_pwm.apply, \
                C.u_pwm.count_o,C.u_pwm.count_down_o,C.u_pwm.biased_q,C.u_pwm.last_slot_q, \
                C.u_pwm.period_evt_o,C.u_pwm.configured_q,C.u_pwm.pwm_raw_o}
`define HCORE dut.u_core
`define HPWM dut.u_core.u_pwm
initial begin
    if (ref_h.MIN_DEAD_TICKS!=dut.MIN_DEAD_TICKS ||
        ref_h.PHASE_TIMEOUT_TICKS!=dut.PHASE_TIMEOUT_TICKS ||
        ref_h.TIMEOUT_TICKS!=dut.TIMEOUT_TICKS) $fatal(1,"reference parameters differ");
end
integer verified=0, committed=0, vetoed=0;
reg [108:0] old_banks;
reg update_expected;
task automatic check_equivalence;
    begin
        if (`OBS(dut.u_core)!==`OBS(ref_h) || `BANKS(dut.u_core.u_pwm)!==`BANKS(ref_h.u_pwm))
            $fatal(1,"Core differs from H, t=%0t",$time);
        if (`HPWM.reload_select!=={2{ref_h.u_pwm.apply}} || (^`HPWM.reload_select)===1'bx)
            $fatal(1,"partial or premature timer reload at t=%0t",$time);
        if ((^`HPWM.bank_apply)===1'bx || `HPWM.bank_apply!=={7{ref_h.u_pwm.apply}})
            $fatal(1,"partial/late bank enable at t=%0t",$time);
    end
endtask
always @(posedge m) if(dut.rst_m_n===1'b1) begin
    check_equivalence();
    old_banks=`BANKS(dut.u_core.u_pwm);
    update_expected=ref_h.u_pwm.apply;
    verified=verified+1;
    if(update_expected) committed=committed+1;
    if(ref_h.cancel_cfg || (ref_h.u_pwm.take_cfg && !ref_h.u_pwm.cfg_ok)) vetoed=vetoed+1;
    #0.001;
    if(dut.rst_m_n===1'b1) begin
        check_equivalence();
        if(!update_expected && `BANKS(dut.u_core.u_pwm)!==old_banks)
            $fatal(1,"active data changed outside apply");
    end
end
final $display("LOCKSTEP checked=%0d committed=%0d vetoed=%0d",verified,committed,vetoed);
`undef HCORE
`undef HPWM
`undef BANKS
`undef OBS
