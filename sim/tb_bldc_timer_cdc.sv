`timescale 1ns/1ps
`default_nettype none
// Focused real-CDC/real-consumer integration. Minimal core CONTROL MODEL only.
module tb_bldc_timer_cdc;
    reg bc=0, mc=0, br=0, mr=0;
    always #27.778 bc=~bc;
    always #5 mc=~mc;
    wire rb,rm,bu,mu,ready,done,mvalid,mstop,sack;
    reg valid=0, sstop=0, pending=0, ack=0, run_en=0, start_request=0;
    reg [121:0] shadow=0, frozen=0;
    wire [121:0] payload;
    reg [3:0] result=0;
    wire [3:0] source_result;
    wire slot,evt,step,down;
    wire [15:0] count,arr;
    wire [1:0] align_mode;
    wire [2:0] raw,hi,lo;
    wire apply=pending && !mstop && slot;
    wire complete=pending && (mstop || slot);
    bldc_cdc cdc (
        .clk_bus_i(bc),.rst_bus_ni(br),.clk_motor_i(mc),.rst_motor_ni(mr),.safe_async_ni(1'b1),
        .rst_bus_link_no(rb),.rst_motor_link_no(rm),.s_link_up_o(bu),.m_link_up_o(mu),
        .s_cfg_valid_i(valid),.s_cfg_ready_o(ready),.s_cfg_data_i(frozen),
        .s_cfg_done_o(done),.s_cfg_result_o(source_result),
        .m_cfg_valid_o(mvalid),.m_cfg_ready_i(!pending),.m_cfg_data_o(payload),
        .m_cfg_done_i(complete),.m_cfg_result_i(result),
        .s_cmd_valid_i(1'b0),.s_cmd_opcode_i(3'b0),.s_cmd_arg_i(32'b0),
        .m_cmd_ready_i(1'b1),.m_cmd_done_i(1'b0),.m_cmd_result_i(4'b0),
        .s_stop_req_i(sstop),.s_stop_ack_o(sack),.m_stop_req_o(mstop),.m_stop_ack_i(ack),
        .s_snap_valid_i(1'b0),.m_snap_ready_i(1'b1),.m_snap_done_i(1'b0),.m_snap_data_i(48'b0)
    );
    bldc_timer_pwm_harness dut (
        .clk_motor_i(mc),.rst_motor_ni(rm),.run_i(run_en),.stop_i(mstop),.cfg_apply_i(apply),
        .psc_next_i(payload[15:0]),.arr_next_i(payload[31:16]),.align_next_i(payload[96:95]),
        .ccr_u_next_i(payload[48:32]),.ccr_v_next_i(payload[65:49]),.ccr_w_next_i(payload[82:66]),
        .sync_rect_next_i(payload[113]),.phase_cmd_i(6'b010101),
        .count_o(count),.arr_active_o(arr),.align_active_o(align_mode),.count_down_o(down),
        .count_step_o(step),.period_evt_o(evt),.update_slot_o(slot),
        .pwm_raw_o(raw),.hi_req_o(hi),.lo_req_o(lo)
    );
    // No pending payload register: the B frozen mailbox remains the data owner.
    always @(posedge mc or negedge rm) begin
        if(!rm) begin pending<=0; ack<=0; run_en<=0; result<=0; end
        else begin
            ack<=mstop;
            if(mstop) run_en<=0;
            else if(start_request) run_en<=1;
            if(mvalid && !pending) pending<=1;
            if(complete) begin pending<=0; result<=mstop ? 4'd4 : 4'd0; end
        end
    end
    always @(negedge rb) begin frozen=0; shadow=0; valid=0; sstop=0; end
    integer applied=0,completed=0,checked=0,mode,k;
    reg [121:0] expected_frozen=0;
    reg outstanding=0;
    reg [15:0] expected_arr=0;
    reg [1:0] expected_align=0;
    reg [16:0] expected_ccr[0:2];
    reg [2:0] expected_raw;
    bit applied_here, running_here;
    always @(posedge bc or negedge rb) begin
        if(!rb) outstanding=0;
        else begin
            if(valid && ready) begin expected_frozen=frozen; outstanding=1; end
            if(outstanding && frozen!==expected_frozen) $fatal(1,"CHECK frozen source changed before done");
            if(done) begin
                if(!outstanding) $fatal(1,"CHECK stale done");
                outstanding=0; completed=completed+1;
            end
        end
    end
    always @(posedge mc) begin
        applied_here=apply; running_here=run_en;
        if(!rm) begin
            expected_arr=0; expected_align=0;
            expected_ccr[0]=0; expected_ccr[1]=0; expected_ccr[2]=0;
        end else if(apply) begin
            if(payload!==expected_frozen) $fatal(1,"CHECK CDC payload incoherent");
            expected_arr=expected_frozen[31:16]; expected_align=expected_frozen[96:95];
            expected_ccr[0]=expected_frozen[48:32];
            expected_ccr[1]=expected_frozen[65:49];
            expected_ccr[2]=expected_frozen[82:66];
            applied=applied+1;
        end
        #1;
        if(arr!==expected_arr || align_mode!==expected_align) $fatal(1,"CHECK active config changed outside apply");
        for(integer j=0;j<3;j=j+1)
            expected_raw[j]=(align_mode==2 && arr!=0 && down) ? count<=expected_ccr[j] : count<expected_ccr[j];
        if(raw!==expected_raw) $fatal(1,"CHECK three CCR fields not atomic");
        if(applied_here && running_here && (!evt || count!=((align_mode==1)?arr:0)))
            $fatal(1,"CHECK runtime apply not on old period end / new frame origin");
        if(mstop && (hi!=0 || lo!=0)) $fatal(1,"CHECK STOP requests not cleared");
        checked=checked+1;
    end
    task automatic set_shadow(input integer m,p,a,u,v,w);
        begin
            shadow=0; shadow[15:0]=p; shadow[31:16]=a; shadow[96:95]=m;
            shadow[48:32]=u; shadow[65:49]=v; shadow[82:66]=w; shadow[113]=1;
        end
    endtask
    task automatic submit;
        begin
            @(negedge bc); while(!ready) @(negedge bc);
            frozen=shadow; valid=1;
            @(posedge bc); @(negedge bc); valid=0;
            // Editing shadow after COMMIT must never leak into this frame.
            shadow=~shadow;
        end
    endtask
    task automatic finish_config(input integer code);
        begin
            while(!done) @(negedge bc);
            if(source_result!==code[3:0]) $fatal(1,"CHECK wrong CDC result");
            @(negedge bc);
        end
    endtask
    integer before_abort;
    initial begin
        expected_ccr[0]=0; expected_ccr[1]=0; expected_ccr[2]=0;
        #100 br=1; mr=1;
        wait(bu && mu);
        for(mode=0;mode<3;mode=mode+1) begin
            set_shadow(mode,2,200,0,100,200); submit(); finish_config(0);
            @(negedge mc); start_request=1; @(negedge mc); start_request=0;
            repeat(20) @(negedge mc);
            set_shadow(mode,1,300,1,0,300); submit(); finish_config(0);
            // Current long frame leaves sufficient time to deliver STOP before boundary.
            before_abort=applied;
            set_shadow(mode,0,1,1,1,0); submit();
            @(negedge bc); sstop=1;
            finish_config(4);
            wait(sack); @(negedge bc); sstop=0; wait(!sack);
            if(applied!=before_abort) $fatal(1,"CHECK aborted cfg was applied");
        end
        // Bus-only reset must reach the actual motor-domain active consumers.
        @(negedge bc); br=0; #1;
        if(arr!==0 || raw!==0 || hi!==0 || lo!==0) $fatal(1,"CHECK link reset did not reset consumers");
        #100 br=1; wait(bu && mu);
        set_shadow(1,0,3,0,2,4); submit(); finish_config(0);
        repeat(10) @(negedge mc);
        if(applied!=7 || completed!=10) $fatal(1,"CHECK integration coverage incomplete");
        $display("PASS: CDC + real timer/PWM checked=%0d applies=%0d completions=%0d (3 ABORTED)",checked,applied,completed);
        $finish;
    end
    initial begin #200000; $fatal(1,"TIMEOUT CDC integration"); end
endmodule
`default_nettype wire
