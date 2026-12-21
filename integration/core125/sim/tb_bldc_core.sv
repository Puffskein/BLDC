`timescale 1ns/1ps
module tb_bldc_core #(parameter integer DT_W=12, HALF_NS=5);
    `include "bldc_defs.svh"
    localparam integer LIMIT=32;
    localparam [5:0] UV=6'b00_11_01, UW=6'b11_00_01, VW=6'b11_01_00;
    reg clk=0, enable_clk=1, rst_n=1, safe_n=1, brk=0;
    reg [2:0] hall=1;
    reg cfg=0, cmd=0, snap=0, stop=0;
    reg [CFG_10K_W-1:0] data;
    reg [2:0] op=0;
    reg [31:0] arg=0;
    wire cr,cd,mr,md,ack,sr,sd,irq;
    wire [3:0] result,reply;
    wire [81:0] status;
    wire [2:0] hi,lo;
    integer cycles=0, cfg_in=0, cfg_out=0, cmd_in=0, cmd_out=0;
    always #HALF_NS if (enable_clk) clk=~clk;
    bldc_core #(.DT_W(DT_W),.MIN_DEAD_TICKS(3),.PHASE_TIMEOUT_TICKS(LIMIT)) dut (
        .clk_motor_i(clk), .rst_motor_ni(rst_n), .safe_async_ni(safe_n),
        .cfg_valid_i(cfg), .cfg_data_i(data), .cfg_ready_o(cr), .cfg_done_o(cd), .cfg_result_o(result),
        .cmd_valid_i(cmd), .cmd_opcode_i(op), .cmd_arg_i(arg), .cmd_ready_o(mr),
        .cmd_done_o(md), .cmd_result_o(reply), .stop_req_i(stop), .stop_ack_o(ack),
        .snap_valid_i(snap), .snap_ready_o(sr), .snap_done_o(sd), .snap_data_o(status),
        .hall_async_i(hall), .break_async_i(brk), .irq_motor_o(irq), .hi_on_o(hi), .lo_on_o(lo)
    );
    always @(posedge clk) begin
        cycles=cycles+1;
        if (cfg && cr) cfg_in=cfg_in+1;
        if (cd) cfg_out=cfg_out+1;
        if (cmd && mr) cmd_in=cmd_in+1;
        if (md) cmd_out=cmd_out+1;
        if (cycles>1 && (hi & lo)!==0) $fatal(1,"unknown or overlapping gate outputs");
        if ((stop || brk || !safe_n || !rst_n) && cycles>1 && {hi,lo}!==0) $fatal(1,"kill");
        if (dut.set_phase !== (dut.execute && op==CMD_SET_PHASE)) $fatal(1,"phase write vs reply");
        if (dut.start_pwm !== (dut.execute && op==CMD_START)) $fatal(1,"start vs reply");
        if (dut.clear_fault !== ((dut.execute && op==CMD_CLEAR_FAULT) ? arg[3:0] : 4'b0))
            $fatal(1,"clear vs reply");
    end
    function automatic [CFG_10K_W-1:0] pack(input [12:0] k,input [16:0] width,
        input [DT_W-1:0] dead,input [7:0] mask);
        pack={mask,1'b0,16'd0,2'd0,dead,width,width,width,k};
    endfunction
    function automatic [31:0] phase(input [15:0] n,input [2:0] h,input [5:0] action);
        phase={7'd0,n,h,action};
    endfunction
    task tick;
        begin @(posedge clk); #1; end
    endtask
    task command(input [2:0] code,input [31:0] a,input [3:0] expect_result);
        begin
            if (!mr) $fatal(1,"unexpected command backpressure");
            op=code; arg=a; cmd=1; tick(); cmd=0;
            if (md!==1 || reply!==expect_result)
                $fatal(1,"op=%0d arg=%h got %d expected %d at %0d",code,a,reply,expect_result,cycles);
            tick();
            if (md!==0 || reply!==expect_result) $fatal(1,"result must persist");
        end
    endtask
    task configure(input [CFG_10K_W-1:0] payload,input [3:0] expected);
        begin
            data=payload; cfg=1; @(negedge clk);
            while (!cr) @(negedge clk);
            tick(); cfg=0;
            while (!cd) tick();
            if (cd!==1 || result!==expected) $fatal(1,"config %d expected %d",result,expected);
            tick();
            if (cd!==0 || result!==expected) $fatal(1,"config result hold");
        end
    endtask
    task capture;
        begin
            snap=1; tick(); snap=0;
            if (!sd || status[47:39]!==0 || status[31:28]!==0) $fatal(1,"snapshot");
            tick();
            if (sd) $fatal(1,"double snapshot");
        end
    endtask
    task wait_preview(input [2:0] h);
        begin
            hall=h;
            @(negedge clk);
            while (!dut.hall_update) @(negedge clk);
            if (dut.u_hall.hall_sync_q!==h) $fatal(1,"unexpected Hall preview");
        end
    endtask
    task launch;
        begin
            capture();
            command(CMD_SET_PHASE,phase(status[15:0],status[18:16],UV),RES_OK);
            command(CMD_START,0,RES_OK);
            if (!dut.running) $fatal(1,"start failed");
        end
    endtask
    // launch() returns one edge after START. At E4 the old request has
    // exactly one dead tick remaining. Inspect the accepting edge itself.
    task automatic swap_on_expiry(input [5:0] action, input [5:0] retained,
                                  input [5:0] final_drive, input bit reject);
        integer j;
        begin
            launch(); repeat(2) tick();
            if ({hi,lo}!==0 || !mr) $fatal(1,"bad E3 precondition");
            op=CMD_SET_PHASE;
            arg=phase(status[15:0]+reject,status[18:16],action); cmd=1;
            tick(); cmd=0;
            if (!md || reply!==(reject?RES_STALE_PHASE:RES_OK))
                $fatal(1,"phase result at expiry");
            for (j=4; j<8; j=j+1) begin
                if ({hi,lo}!==retained)
                    $fatal(1,"E%0d wrong gates during phase change: action=%b got=%b expected=%b",j,action,{hi,lo},retained);
                tick();
            end
            if ({hi,lo}!==final_drive) $fatal(1,"wrong E8 drive");
            stop=1; tick(); stop=0; tick();
        end
    endtask
    // Simultaneously commit a 100% -> 0% duty change and request UV -> VW.
    // The new source must never consume the last high sample of the old frame.
    task automatic change_on_boundary(input bit kill);
        begin
            configure(pack(5000,10000,3,8'h7e),RES_OK);
            launch(); // E1
            data=pack(3750,0,3,8'h7e); cfg=1; tick(); cfg=0;
            repeat(9997) tick();
            if (!dut.cfg_pending_q || !dut.pwm_ready || !mr || {hi,lo}!==6'b001010)
                $fatal(1,"missing E9999 precondition");
            op=CMD_SET_PHASE; arg=phase(status[15:0],status[18:16],VW);
            cmd=1; stop=kill; tick(); cmd=0;
            if (!md || reply!==(kill?RES_ABORTED:RES_OK) || dut.period_evt!==!kill ||
                {hi,lo}!==0 || cd!==kill) $fatal(1,"frame-end command arbitration");
            if (kill && (result!==RES_ABORTED || !ack)) $fatal(1,"frame-end STOP");
            if (dut.u_pwm.rate_q!==(kill?5000:3750) ||
                dut.u_pwm.compare.ccr_u_q!==(kill?10000:0) ||
                dut.u_pwm.compare.ccr_v_q!==(kill?10000:0) ||
                dut.u_pwm.compare.ccr_w_q!==(kill?10000:0) ||
                dut.phase_q!==(kill?6'b0:VW)) $fatal(1,"frame-end active state");
            tick();
            if (cd!==!kill || (!kill && result!==RES_OK)) $fatal(1,"frame-end config reply");
            repeat(6) begin
                if (hi!==0) $fatal(1,"new phase used an old compare");
                tick();
            end
            if (lo!==(kill?3'b000:3'b100)) $fatal(1,"return phase after frame change");
            stop=1; tick(); stop=0; tick();
        end
    endtask
    integer i,origin,high_ticks;
    reg [81:0] frozen;
    initial begin
        data=pack(5000,2500,3,8'h7e);
        #1; rst_n=0; repeat(3) tick(); rst_n=1; repeat(7) tick();
        if ({hi,lo,irq,ack,dut.running}!==0 || dut.pwm_trip!==1) $fatal(1,"reset");
        command(CMD_START,0,RES_FAULT_ACTIVE);
        command(CMD_CLEAR_FAULT,1,RES_OK);
        command(CMD_START,0,RES_NOT_READY);
        configure(pack(5001,2500,3,8'h7e),RES_INVALID);
        configure(pack(5000,2500,2,8'h7e),RES_LIMIT);
        configure(pack(5000,2500,3,0),RES_INVALID);
        // Accept CFG while rejecting simultaneous START at this endpoint.
        data=pack(5000,2500,3,8'h7e); cfg=1;
        op=CMD_START; arg=0; cmd=1; tick(); cfg=0; cmd=0;
        if (md!==1 || reply!==RES_BUSY || dut.running!==0) $fatal(1,"CFG+START arbitration");
        tick(); tick();
        if (cd!==1 || result!==RES_OK) $fatal(1,"CFG lost");
        repeat(6) tick(); capture();
        if (status[22:0]!=={2'b00,2'b11,3'd1,16'd1}) $fatal(1,"first Hall %h",status);
        frozen=status;
        command(CMD_SET_IRQ_MASK,2,RES_OK);
        if (!irq) $fatal(1,"masked pending");
        command(CMD_CLEAR_IRQ,2,RES_OK);
        if (irq || status!==frozen) $fatal(1,"W1C changed snapshot");
        command(CMD_SET_PHASE,phase(1,1,6'b01_01_01),RES_INVALID);
        command(CMD_SET_PHASE,phase(1,1,UV),RES_OK);
        wait_preview(3);
        command(CMD_START,0,RES_STALE_PHASE);
        if (dut.running || dut.phase_valid_q) $fatal(1,"stale preselection");
        command(CMD_SET_PHASE,phase(1,1,UV),RES_STALE_PHASE);
        command(CMD_SET_PHASE,phase(2,3,UV),RES_OK);
        command(CMD_START,0,RES_OK); origin=cycles-1;
        $display("PASS boot, config guard, frozen snapshot, W1C and stale START");
        // The first high-side pulse starts 3 dead clocks after the first
        // request sample (one clock after START). Check all six wires.
        high_ticks=0;
        for (i=1;i<=28;i=i+1) begin
            if (i>1) tick();
            if (hi!==(i>=4?3'b001:3'b000) || lo!==(i>=4?3'b010:3'b000))
                $fatal(1,"initial six-step / deadtime tick %0d",i);
        end
        data=pack(3750,3750,3,8'h7e); cfg=1; tick(); cfg=0;
        while (cycles-origin<9999) begin
            tick();
            if (dut.period_evt || cd || dut.u_pwm.rate_q!==5000) $fatal(1,"early frame update");
        end
        tick(); cfg=0;
        if (!dut.period_evt || dut.u_pwm.rate_q!==3750) $fatal(1,"frame boundary");
        tick();
        if (!cd || result!==RES_OK) $fatal(1,"runtime config result");
        // The new K gives 7500 effective steps, 5000 high clocks before deadtime.
        for (i=1;i<=10000;i=i+1) begin
            if (i>1) tick();
            if (dut.period_evt!==(i==10000)) $fatal(1,"10k cadence");
            if (hi[0]) high_ticks=high_ticks+1;
            if (lo!==2 || hi[2:1]!==0) $fatal(1,"return or floating phase");
        end
        if (high_ticks!==4997) $fatal(1,"measured high %d", high_ticks);
        // W1C samples a registered event on the next rising edge.
        command(CMD_CLEAR_IRQ,1,RES_OK);
        if (!dut.pending_q[0]) $fatal(1,"event lost to simultaneous W1C");
        configure(pack(3750,1000,3,8'h76),RES_BAD_STATE);
        if (!dut.running || dut.u_hall.valid_mask_q!==8'h7e) $fatal(1,"live mask edit");
        $display("PASS two 10000-tick periods, atomic K=5000->3750, six gates and IRQ set priority");
        wait_preview(2);
        command(CMD_SET_PHASE,phase(2,3,UW),RES_STALE_PHASE);
        if (dut.phase_q!==0 || {hi,lo}!==0 || !dut.pending_q[6]) $fatal(1,"stale replacement");
        wait_preview(6);
        command(CMD_SET_PHASE,phase(4,6,VW),RES_STALE_PHASE);
        if ({hi,lo}!==0) $fatal(1,"guessed future phase");
        command(CMD_SET_PHASE,phase(4,6,VW),RES_OK);
        repeat(5) tick();
        if (dut.phase_q!==VW || hi!==2 || lo!==4) $fatal(1,"fresh same-edge phase");
        wait_preview(7); tick();
        if ({hi,lo}!==0 || dut.fault_q!==2 || dut.running) $fatal(1,"illegal Hall shutdown");
        command(CMD_CLEAR_FAULT,2,RES_FAULT_ACTIVE);
        hall=4; repeat(8) tick(); command(CMD_CLEAR_FAULT,2,RES_OK);
        configure(pack(5000,2500,3,8'h7e),RES_OK);
        launch(); wait_preview(5); tick();
        for (i=1;i<LIMIT;i=i+1) begin
            if (i==3) hall=1;
            tick();
            if (!dut.running) $fatal(1,"premature timeout");
        end
        // A fresh command exactly at expiry cannot override the fault.
        command(CMD_SET_PHASE,phase(dut.seq,1,VW),RES_FAULT_ACTIVE);
        if (dut.running || dut.fault_q!==2 || {hi,lo}!==0) $fatal(1,"extended phase deadline");
        command(CMD_CLEAR_FAULT,2,RES_OK);
        $display("PASS simultaneous Hall/SET_PHASE, invalid Hall, non-extending timeout");
        launch(); repeat(5) tick();
        data=pack(3750,3750,3,8'h7e); cfg=1; tick(); cfg=0; repeat(3) tick();
        if (cr || cd) $fatal(1,"no boundary backpressure");
        stop=1; op=CMD_START; cmd=1; tick(); cfg=0; cmd=0;
        if (!ack || {hi,lo}!==0 || !cd || !md || result!==RES_ABORTED || reply!==RES_ABORTED)
            $fatal(1,"STOP drain");
        tick(); stop=0; tick();
        if (ack || dut.running || dut.phase_valid_q) $fatal(1,"STOP recovery");
        command(CMD_START,0,RES_NOT_READY);
        configure(pack(5000,2500,3,8'h7e),RES_OK);
        launch(); repeat(5) tick();
        data=pack(3750,3750,3,8'h7e); cfg=1; tick(); cfg=0; tick();
        if (cd || cr) $fatal(1,"expected update in flight before Break");
        @(negedge clk); enable_clk=0; #2;
        if ({hi,lo}===0) $fatal(1,"no pre-break activity");
        brk=1; #1;
        if ({hi,lo}!==0) $fatal(1,"asynchronous break");
        brk=0; #31;
        if ({hi,lo}!==0) $fatal(1,"stopped clock auto restart");
        enable_clk=1; tick();
        if (cd!==1 || result!==RES_ABORTED) $fatal(1,"pending configuration survived Break");
        repeat(5) tick(); capture();
        if (status[24]!==1 || !status[34] || !status[23]) $fatal(1,"Break record");
        command(CMD_CLEAR_FAULT,1,RES_OK);
        command(CMD_START,0,RES_NOT_READY);
        configure(pack(5000,2500,3,8'h7e),RES_OK);
        command(CMD_START,0,RES_STALE_PHASE);
        launch(); repeat(6) tick();
        command(CMD_SW_FAULT,0,RES_OK);
        if (dut.fault_q!==4 || {hi,lo}!==0) $fatal(1,"software fault");
        command(CMD_CLEAR_FAULT,4,RES_OK);
        launch(); repeat(6) tick();
        #1; safe_n=0; #1;
        if ({hi,lo}!==0) $fatal(1,"safety inhibit");
        tick(); safe_n=1; repeat(8) tick();
        if ({hi,lo,dut.configured_q,dut.running,dut.phase_valid_q,irq,status}!==0)
            $fatal(1,"old state after reset");
        command(CMD_CLEAR_FAULT,1,RES_OK);
        configure(pack(5000,2500,3,8'h7e),RES_OK); repeat(4) tick();
        swap_on_expiry(VW,6'b000000,6'b010100,0);
        swap_on_expiry(UW,6'b001000,6'b001100,0);
        swap_on_expiry(UV,6'b001010,6'b001010,0);
        swap_on_expiry(VW,6'b001010,6'b001010,1);
        // External STOP must reject CLEAR. An internal fault stop must
        // permit a new CLEAR on the very first eligible recovery edge.
        brk=1; tick(); brk=0; repeat(2) tick();
        stop=1; command(CMD_CLEAR_FAULT,1,RES_ABORTED);
        if (!dut.pwm_trip || !dut.fault_q[0]) $fatal(1,"STOP allowed external CLEAR");
        stop=0; tick(); brk=1; tick(); brk=0; repeat(2) tick();
        command(CMD_CLEAR_FAULT,1,RES_OK);
        if (dut.pwm_trip || dut.fault_q!==0 || dut.running) $fatal(1,"first clear lost");
        $display("PASS E4 old-target cancellation, unchanged bridge, duplicate/stale commands, STOP/CLEAR");
        // Inject release skew at the synchronization boundary. This checks
        // digital arbitration, not metastability or physical pulse width.
        brk=1; tick(); brk=0; repeat(2) tick();
        force dut.pwm_released=1'b0;
        command(CMD_CLEAR_FAULT,1,RES_NOT_READY);
        if (!dut.pwm_trip || !dut.fault_q[0]) $fatal(1,"PWM release ignored");
        release dut.pwm_released;
        command(CMD_CLEAR_FAULT,1,RES_OK);
        if (dut.pwm_trip || dut.fault_q!==0 || dut.running) $fatal(1,"late PWM recovery");
        brk=1; tick(); brk=0; repeat(2) tick();
        force dut.break_q[1]=1'b1;
        command(CMD_CLEAR_FAULT,1,RES_FAULT_ACTIVE);
        if (!dut.pwm_trip || !dut.fault_q[0]) $fatal(1,"Core release ignored");
        release dut.break_q[1]; tick();
        command(CMD_CLEAR_FAULT,1,RES_OK);
        if (dut.pwm_trip || dut.fault_q!==0 || dut.running) $fatal(1,"skew recovery");
        $display("PASS both directions of release skew and fresh CLEAR");
        change_on_boundary(0); change_on_boundary(1);
        $display("PASS simultaneous frame-end duty/phase update, with and without STOP");
        if (cfg_in!=cfg_out || cmd_in!=cmd_out) $fatal(1,"response accounting");
        $display("PASS STOP drain, stopped-clock Break, SW fault, loss of safety and restart interlock");
        $display("PASS core: DT_W=%0d period_ns=%0d cfg=%0d cmd=%0d cycles=%0d",DT_W,2*HALF_NS,cfg_in,cmd_in,cycles);
        $finish;
    end
    initial begin #1000000; $fatal(1,"timeout"); end
endmodule
