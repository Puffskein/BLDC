`timescale 1ns/1ps
module compare_pwm;
 reg clk=0,nrst=1,start=0,stop=0,clear=0,cfg=0,rect=0;
 reg [1:0] align=0;
 reg [12:0] k=5000;
 reg [16:0] u=0,v=3333,z=10000;
 reg [11:0] dead=3;
 reg [5:0] phase=6'b00_11_01;
 reg [2:0] cancel=0;
 wire [34:0] e; 
 bldc_pwm_10khz_e #(.FROZEN_CFG(1),.LEG_CANCEL(1)) dut_e(
  .clk_motor_i(clk), .rst_motor_ni(nrst), .start_i(start), .stop_i(stop), .break_async_i(1'b0),
  .clear_trip_i(clear), .cfg_valid_i(cfg), .cfg_ready_o(e[34]),.cfg_applied_o(e[33]),.cfg_rejected_o(e[32]),
  .rate_code_i(k), .align_i(align), .ccr_u_i(u), .ccr_v_i(v), .ccr_w_i(z),
  .dead_ticks_i(dead), .sync_rect_i(rect), .phase_cmd_i(phase), .cancel_i(cancel),
  .running_o(e[31]), .trip_o(e[30]), .count_o(e[29:14]), .count_down_o(e[13]),
  .period_evt_o(e[12]),.count_step_o(e[11]), .pwm_raw_o(e[10:8]),
  .hi_drive_o(e[7:5]),.lo_drive_o(e[4:2]), .release_done_o(e[1]));
 assign e[0]=0;
 wire [34:0] t; 
 bldc_pwm_10khz_t #(.FROZEN_CFG(1),.LEG_CANCEL(1)) dut_t(
  .clk_motor_i(clk), .rst_motor_ni(nrst), .start_i(start), .stop_i(stop), .break_async_i(1'b0),
  .clear_trip_i(clear), .cfg_valid_i(cfg), .cfg_ready_o(t[34]),.cfg_applied_o(t[33]),.cfg_rejected_o(t[32]),
  .rate_code_i(k), .align_i(align), .ccr_u_i(u), .ccr_v_i(v), .ccr_w_i(z),
  .dead_ticks_i(dead), .sync_rect_i(rect), .phase_cmd_i(phase), .cancel_i(cancel),
  .running_o(t[31]), .trip_o(t[30]), .count_o(t[29:14]), .count_down_o(t[13]),
  .period_evt_o(t[12]),.count_step_o(t[11]), .pwm_raw_o(t[10:8]),
  .hi_drive_o(t[7:5]),.lo_drive_o(t[4:2]), .release_done_o(t[1]));
 assign t[0]=0;
 integer total=0,frames=0,tests=0;
 task tick;
 begin
   #5; clk=1; #1;
   if(e!==t || (^e===1'bx)) $fatal(1,"different n=%d e=%h F=%h",total,e,t);
   if (|(e[7:5]&e[4:2])) $fatal(1,"overlap");
   if(e[12]) frames=frames+1;
   #4; clk=0;total=total+1;
 end endtask
 task setup(input integer mode,rate,dt,sy);
 integer bound,j;
 begin
   nrst=0;repeat(3)tick();nrst=1;repeat(3)tick();
   clear=1;tick();clear=0;tick();
   align=mode;k=rate;dead=dt;rect=sy;
   bound=(mode==2)?rate:rate*2;
   u=0;v=bound/3;z=bound;phase=6'b00_11_01;cancel=0;
   tick();cfg=1;tick();cfg=0;
   if(e[33:32]!==2'b10)$fatal(1,"initial config");
   start=1;tick();start=0;
   if(!e[31])$fatal(1,"start");
   for(j=1;j<=20000;j=j+1) begin
     if(j==130 || j==4110 || j==10100 || j==17650) begin
       cancel=7; phase={phase[3:0],phase[5:4]};
     end else cancel=0;
     if(j==4080) begin k=3751;u=3001;v=1777;z=777;end
     if(j==4090) cfg=1;
     tick();
     if(e[12]!==(j==10000 || j==20000))$fatal(1,"frame at %d",j);
     if(j==10000) begin if(!e[33])$fatal(1,"frame config");cfg=0;end
   end
   stop=1;tick();stop=0;tick();tests=tests+1;
 end endtask
 integer i;
 initial begin
  #1;
  for(i=0;i<3;i=i+1) begin
    setup(i,2500,1,0);setup(i,2501,3,1);setup(i,3750,300,0);
    setup(i,4999,4095,1);setup(i,5000,120,1);
  end
  $display("PASS: PWM E vs F ticks=%0d frames=%0d cases=%0d",total,frames,tests);$finish;
 end
endmodule
