// Shared ICB bus-functional master. All expected values come from the test.
localparam [31:0] BASE=32'h1004_0000;
localparam [11:0] ID='h00, STATUS='h04, FLAGS='h08, RESULT='h0c,
    RATE='h10, U='h14, V='h18, W='h1c, MODE='h20, HALL_CFG='h24,
    COMMIT='h28, ARG='h2c, CMD='h30, SNAP_REQ='h34, STOP='h38, SEQ='h3c,
    APPLIED='h40, STATE='h44, CAUSES='h48, TICKS='h4c, SPEED='h50;
localparam [2:0] START=0, SET_PHASE=1, CLEAR_IRQ=2, CLEAR_FAULT=3, IRQ_MASK=4, SW_FAULT=5;
reg b=0, m=0, ben=1, men=1, rst=1, mrst=1, safe=1, brake=0;
reg [2:0] hall=1;
integer offset=0;
always #25 if(ben) b=~b;
initial begin
    if (!$value$plusargs("OFFSET_PS=%d",offset)) offset=0;
    #(offset*0.001);
    forever #5 if(men) m=~m;
end
reg cv=0, rd=1, rr=0;
reg [31:0] a=0, wd=0;
reg [3:0] wm=0;
wire cr, rv, err, irq;
wire [2:0] hi, lo;
wire [31:0] data;
integer accepted=0, responded=0, cancelled=0, cycles=0, frames=0, transfers=0;
integer cfg_tx=0, cmd_tx=0, snap_tx=0;
reg [31:0] r, state, causes, ticks, speed;
`ifdef CHECK_S2_INPUT
wire trip_wire;
bldc_board_io board_io (
    .s2_i(brake), .diag_gpio_i({1'b0,hall}), .hall_pad_i(3'b000),
    .break_async_o(trip_wire), .hall_async_o(),
    .hi_on_i(hi), .lo_on_i(lo), .pad_oe_o(), .hin_o(), .lin_o()
);
`else
wire trip_wire = brake;
`endif
bldc_icb #(.MIN_DEAD_TICKS(3)) dut (
    .clk_bus_i(b), .rst_bus_ni(rst), .clk_motor_i(m), .rst_motor_ni(mrst),
    .safe_async_ni(safe), .hall_async_i(hall), .break_async_i(trip_wire),
    .icb_cmd_valid_i(cv), .icb_cmd_ready_o(cr), .icb_cmd_addr_i(a),
    .icb_cmd_read_i(rd), .icb_cmd_wdata_i(wd), .icb_cmd_wmask_i(wm),
    .icb_rsp_valid_o(rv), .icb_rsp_ready_i(rr), .icb_rsp_rdata_o(data),
    .icb_rsp_err_o(err), .hi_on_o(hi), .lo_on_o(lo), .irq_o(irq));

always @(posedge b) if(rst) begin
    if (cv && cr) accepted=accepted+1;
    if (rv && rr) responded=responded+1;
    if (accepted-responded-cancelled<0 || accepted-responded-cancelled>1)
        $fatal(1,"ICB accounting");
end
always @(negedge rst) if (rv===1) cancelled=cancelled+1;
always @(posedge m) begin
    cycles=cycles+1;
    if (dut.m_cfg_valid && dut.m_cfg_ready) cfg_tx=cfg_tx+1;
    if (dut.m_cmd_valid && dut.m_cmd_ready) cmd_tx=cmd_tx+1;
    if (dut.m_snap_valid && dut.m_snap_ready) snap_tx=snap_tx+1;
    if (dut.u_core.period_evt) frames=frames+1;
    #1;
    if ((^{hi,lo})===1'bx || |(hi & lo)) $fatal(1,"unknown/overlap");
    if ((!dut.rst_m_n || brake || !dut.u_core.running || !dut.u_core.phase_valid_q)
            && {hi,lo}!==0) $fatal(1,"unexpected drive");
end

// Check the source contract independently of the mailbox internals.
reg [102:0] frozen_cfg;
reg [27:0] frozen_cmd;
reg [2:0] flight;
always @(posedge b or negedge dut.rst_b_n) begin
    if (!dut.rst_b_n) flight=0;
    else begin
        if (flight[0] && dut.s_cfg_data!==frozen_cfg) $fatal(1,"payload changed while busy");
        if (flight[1] && {dut.s_cmd_opcode,dut.s_cmd_arg}!==frozen_cmd)
            $fatal(1,"command changed while busy");
        if (dut.s_cfg_valid && dut.s_cfg_ready) begin
            if (flight[0]) $fatal(1,"two configs");
            frozen_cfg=dut.s_cfg_data; flight[0]=1;
        end
        if (dut.s_cmd_valid && dut.s_cmd_ready) begin
            if (flight[1]) $fatal(1,"two commands");
            frozen_cmd={dut.s_cmd_opcode,dut.s_cmd_arg}; flight[1]=1;
        end
        if (dut.s_snap_valid && dut.s_snap_ready) begin
            if (flight[2]) $fatal(1,"two snapshots");
            flight[2]=1;
        end
        if (dut.s_cfg_done) begin
            if (!flight[0] || dut.s_cfg_result!==dut.m_cfg_result) $fatal(1,"CFG ack");
            flight[0]=0;
        end
        if (dut.s_cmd_done) begin
            if (!flight[1] || dut.s_cmd_result!==dut.m_cmd_result) $fatal(1,"CMD ack");
            flight[1]=0;
        end
        if (dut.s_snap_done) begin
            if (!flight[2] || dut.s_snap_data!==dut.m_snap_data) $fatal(1,"SNAP ack");
            flight[2]=0;
        end
    end
end
always @(posedge m) if (dut.rst_m_n) begin
    if (dut.m_cfg_valid && (!flight[0] || dut.m_cfg_data!==frozen_cfg))
        $fatal(1,"torn CFG");
    if (dut.m_cmd_valid && (!flight[1] || {dut.m_cmd_opcode,dut.m_cmd_arg}!==frozen_cmd))
        $fatal(1,"torn CMD");
    if (dut.m_snap_valid && !flight[2]) $fatal(1,"orphan SNAP");
end

task automatic xfer(input bit read_i,input [31:0] addr,input [31:0] val,
                     input [3:0] be,input bit expect_error,input integer stall);
    reg [31:0] saved;
    begin
        @(negedge b);
        a=addr; rd=read_i; wd=val; wm=be; cv=1; rr=0;
        do @(posedge b); while(cr!==1'b1);
        @(negedge b); cv=0;
        if (rv!==1 || err!==expect_error || (^data)===1'bx)
            $fatal(1,"ICB address=%h value=%h err=%b expected=%b",addr,val,err,expect_error);
        if ((expect_error || !read_i) && data!==0) $fatal(1,"unexpected return data");
        saved=data;
        repeat(stall) begin
            @(negedge b);
            if (rv!==1 || cr!==0 || err!==expect_error || data!==saved)
                $fatal(1,"stall changed response");
        end
        r=saved; rr=1;
        @(negedge b); rr=0;
        if (rv!==0) $fatal(1,"duplicate response");
        transfers=transfers+1;
    end
endtask
task automatic wr(input [11:0] off,input [31:0] val);
    xfer(0,BASE+off,val,15,0,0);
endtask
task automatic read_reg(input [11:0] off);
    xfer(1,BASE+off,0,0,0,0);
endtask
task automatic check_reg(input [11:0] off,input [31:0] val);
    begin
        read_reg(off);
        if(r!==val) $fatal(1,"offset=%h got=%h expected=%h",off,r,val);
    end
endtask
task automatic wait_flag(input [7:0] bits);
    integer k;
    begin
        r=0;
        for(k=0;k<950 && ((r & bits)!=bits);k=k+1) read_reg(FLAGS);
        if ((r & bits)!==bits) $fatal(1,"timeout flags=%h wanted=%h",r,bits);
    end
endtask
task automatic transact(input [11:0] off,input [31:0] value,input [7:0] bit_done);
    begin
        wr(FLAGS,bit_done*17);
        wr(off,value);
        wait_flag(bit_done);
        if ((r & (bit_done<<4))!=0) $fatal(1,"rejected operation off=%h",off);
    end
endtask
task automatic command(input [2:0] op,input [31:0] arg,input [3:0] code);
    begin
        wr(ARG,arg); transact(CMD,op,2); read_reg(RESULT);
        if (r[7:4]!==code) $fatal(1,"cmd=%d got=%d expected=%d",op,r[7:4],code);
    end
endtask
task automatic commit_cfg(input [3:0] code);
    begin
        transact(COMMIT,1,1); read_reg(RESULT);
        if (r[3:0]!==code) $fatal(1,"cfg got=%d expected=%d",r[3:0],code);
    end
endtask
task automatic snapshot;
    begin
        transact(SNAP_REQ,1,4); read_reg(STATUS);
        if(!r[5] || r[3]) $fatal(1,"SNAP done without valid data");
        read_reg(STATE); state=r; read_reg(CAUSES); causes=r;
        read_reg(TICKS); ticks=r; read_reg(SPEED); speed=r;
    end
endtask
task automatic boot;
    begin
        #1; rst=0; mrst=0; repeat(4) @(negedge b);
        rst=1; #7; mrst=1;
        repeat(10) @(negedge b);
        check_reg(ID,32'h424c4402); check_reg(STATUS,1);
        check_reg(SEQ,0); check_reg(FLAGS,0);
    end
endtask
task automatic defaults;
    begin
        wr(RATE,5000); wr(U,10000); wr(V,5678); wr(W,1234);
        wr(MODE,3); wr(HALL_CFG,32'h007e0004);
    end
endtask
task automatic start_uv;
    begin
        snapshot();
        if (state[20:16]!==5'b11001) $fatal(1,"expected legal Hall=1");
        command(SET_PHASE,{7'b0,state[15:0],state[18:16],6'b00_11_01},0);
        command(START,0,0);
        if ({hi,lo}!==6'b001010) $fatal(1,"expected UV");
    end
endtask
task automatic finish_test;
    begin
        repeat(5) @(negedge b);
        if (flight!==0 || rv || accepted!=responded+cancelled)
            $fatal(1,"outstanding transactions");
        $display("ICB accepted=%0d responded=%0d cancelled=%0d motor CFG=%0d CMD=%0d SNAP=%0d",
            accepted,responded,cancelled,cfg_tx,cmd_tx,snap_tx);
    end
endtask
initial begin
    #1500000;
    $fatal(1,"watchdog time=%t offset=%d pc_addr=%h links=%b%b",$time,offset,a,dut.rst_b_n,dut.rst_m_n);
end
