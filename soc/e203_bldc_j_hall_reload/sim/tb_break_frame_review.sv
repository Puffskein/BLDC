`timescale 1ns/1ps
`default_nettype none
module tb_break_frame_review;
  `include "master.svh"
  integer start_cycle, lead, target, fa, phase_off;
  reg applied;
  always @(posedge dut.u_core.running) start_cycle=cycles;
  reg inhibited=0;
  always @(hi or lo or inhibited) if (inhibited && {hi,lo}!==0) $fatal(1,"inhibit lost");
  task automatic trial(input integer l);
    begin
      inhibited=0; brake=0; hall=1;
      boot(); command(CLEAR_FAULT,1,0); defaults(); commit_cfg(0); start_uv();
      wr(FLAGS,255); wr(RATE,3750); wr(U,7500); wr(V,4001); wr(W,309); wr(COMMIT,1);
      wait(dut.u_core.cfg_pending_q===1);
      target=start_cycle+10000;
      while(cycles<target-l-1) @(negedge m);
      if (!dut.u_core.cfg_pending_q || cycles!=target-l-1 || {hi,lo}!==6'b001010) $fatal(1,"setup");
      brake=1;
      #1; inhibited=1;
      if({hi,lo}!==0) $fatal(1,"gates did not close");
      phase_off=dut.u_core.running;
      fa=-999;
      repeat(7) begin
          @(posedge m);#2;
          if(dut.u_core.fault_q[0] && fa==-999) fa=cycles-target;
      end
      wait_flag(1);read_reg(RESULT);
      if(fa==-999 || dut.u_core.running || {hi,lo}!==0) $fatal(1,"fault not latched");
      if(!((r[3:0]==0 && dut.u_core.u_pwm.rate_q==3750) || (r[3:0]==4 && dut.u_core.u_pwm.rate_q==5000))) $fatal(1,"result mismatch");
      $display("Break asserted %0d ns before F | gates=0 | running_at_1ns=%0d | fault_at_F%0d | cfg_result=%0d | K=%0d",l*10+5,phase_off,fa,r[3:0],dut.u_core.u_pwm.rate_q);
      applied=(r[3:0]==0);
      if(applied !== (l<=1) || phase_off!==1 || fa!=2-l) $fatal(1,"synchronized boundary mismatch");
      check_reg(SEQ,32'h0002_0002);
      check_reg(APPLIED,applied ? 2 : 1);
      brake=0;repeat(10) @(negedge m);
      command(CLEAR_FAULT,1,0);
      if (dut.u_core.running!==0 || {hi,lo}!==0) $fatal(1,"automatic restart");
      inhibited=0;
      snapshot();
      command(SET_PHASE,{7'b0,state[15:0],state[18:16],6'b00_11_01},applied?0:5);
      command(START,0,applied?0:5);
      if(dut.u_core.running!==applied) $fatal(1,"wrong restart status");
      $display("APPLIED=%0d, after explicit clear, fresh SET_PHASE + START without COMMIT: running=%0d K=%0d",applied?2:1,dut.u_core.running,dut.u_core.u_pwm.rate_q);
      finish_test();
    end
  endtask
  initial begin
    for(lead=3;lead>=0;lead=lead-1) trial(lead);
    $display("PASS: Break frame review");$finish;
  end
endmodule
`default_nettype wire
