`timescale 1ns/1ps
`default_nettype none
`define DEV dut.u_soc.e203_soc_ins.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_perips.u_bldc
`define REG `DEV.u_regs
`define CORE `DEV.u_core
// E203 从 ITCM 启动 cpu_config.c。测试端只驱动板级输入，不代替 CPU 访问总线。
module tb_cpu_config;
    reg clk50 = 0, reset_btn = 1;
    always #10 clk50 = ~clk50;
    initial #2000 reset_btn = 0;  // 保留完整的 PLL 锁定等待和 AON 复位
    wire [2:0] hi, lo;
    e203_primer25k_top dut (
        .clk50(clk50), .reset_btn(reset_btn), .uart_rx(1'b1), .uart_tx(),
        .hall_async_i(3'b001), .break_async_i(1'b0), .hi_on_o(hi), .lo_on_o(lo)
    );

    // 影子值来自 ICB 寄存器，活动值直接观察计时器、PWM 和 Hall 的存储单元。
    wire [15:0] shadow_psc = `REG.timing[15:0], shadow_arr = `REG.timing[31:16];
    wire [16:0] shadow_u = `REG.u, shadow_v = `REG.v, shadow_w = `REG.w;
    wire [11:0] shadow_dead = `REG.mode[11:0];
    wire [15:0] shadow_filter = `REG.hall_cfg[15:0];
    wire [15:0] active_psc = `CORE.u_timer.psc_active_q, active_arr = `CORE.active_arr;
    wire [16:0] active_u = `CORE.u_pwm.ccr_u_q, active_v = `CORE.u_pwm.ccr_v_q;
    wire [16:0] active_w = `CORE.u_pwm.ccr_w_q;
    wire [11:0] active_dead = `CORE.dead_q;
    wire [15:0] active_filter = `CORE.u_hall.filter_ticks_q;
    wire run = `CORE.run;
    wire commit = `REG.commit, cfg_busy = `REG.cfg_busy, cfg_done = `DEV.s_cfg_done;
    wire apply = `CORE.apply;
    wire [15:0] accept_seq = `REG.accept_seq, done_seq = `REG.done_seq;
    wire [15:0] applied_seq = `REG.applied_seq;
    wire [3:0] cfg_result = `REG.cfg_result;

    wire cmd = `DEV.icb_cmd_valid_i && `DEV.icb_cmd_ready_o;
    wire wr = cmd && !`DEV.icb_cmd_read_i, rd = cmd && `DEV.icb_cmd_read_i;
    wire [11:0] offset = cmd ? `DEV.icb_cmd_addr_i[11:0] : 0;
    wire [31:0] write_data = wr ? `DEV.icb_cmd_wdata_i : 0;
    wire rsp = `DEV.icb_rsp_valid_o && `DEV.icb_rsp_ready_i;
    wire [31:0] read_data = rsp ? `DEV.icb_rsp_rdata_o : 0;
    wire icb_err = rsp && `DEV.icb_rsp_err_o;
    reg [7:0] status = 0;  // 最近一次 STATUS 读回
    reg [2:0] stage = 0;   // 已通过的固件检查点
    initial begin
        $dumpfile("config.vcd");
        $dumpvars(0,stage,wr,rd,offset,write_data,rsp,read_data,icb_err,status,
                  shadow_psc,shadow_arr,shadow_u,shadow_v,shadow_w,shadow_dead,shadow_filter,
                  commit,cfg_busy,apply,cfg_done,accept_seq,done_seq,applied_seq,cfg_result,
                  active_psc,active_arr,active_u,active_v,active_w,active_dead,active_filter,
                  run,hi,lo);
        #5000000 $fatal(1,"CPU configuration timeout at checkpoint %0d",stage);
    end

    localparam [110:0] A = {16'd1,16'd999,17'd100,17'd300,17'd500,12'd8,16'd4};
    localparam [110:0] B = {16'd3,16'd1999,17'd400,17'd800,17'd1200,12'd12,16'd6};
    localparam [110:0] BAD = {16'd3,16'd1999,17'd2001,17'd800,17'd1200,12'd12,16'd6};
    wire [110:0] shadow = {shadow_psc,shadow_arr,shadow_u,shadow_v,shadow_w,shadow_dead,shadow_filter};
    wire [110:0] active = {active_psc,active_arr,active_u,active_v,active_w,active_dead,active_filter};
    integer commits = 0, applies = 0, dones = 0;
    reg [110:0] expected = 0;

    // 每个电机时钟沿都检查完整的活动值，捕获逐项生效或提前生效的错误。
    always @(posedge `DEV.clk_motor_i) if (`CORE.rst_motor_ni === 1) begin
        if (apply) begin
            if (applies >= 2 || commits != applies+1)
                $fatal(1,"unexpected apply at stage %0d",stage);
            applies = applies + 1;
            expected = (applies==1) ? A : B;
            $display("APPLY %0d @%0.3f ns",applies,$realtime);
        end
        #1;
        if (active !== expected) $fatal(1,"non-atomic or unexpected active values");
        if ({run,hi,lo,`DEV.hi_on_o,`DEV.lo_on_o} !== 13'b0)
            $fatal(1,"configuration test must remain stopped");
    end

    reg pending = 0, is_read;
    reg [11:0] tag;
    reg [31:0] data;
    reg [3:0] reads = 0;
    task automatic checkpoint(input [31:0] value);
        integer n, applied;
        begin
            if (value !== 32'h43464731 + stage) $fatal(1,"firmware marker %h",value);
            stage = stage + 1;
            n = (stage<=2) ? 1 : stage-1;
            applied = (stage<=2) ? 1 : 2;
            if (reads != 4'hf || status !== 8'h41 || cfg_busy !== 0 ||
                commits != n || dones != n || accept_seq !== n || done_seq !== n ||
                applies != applied || applied_seq !== applied || cfg_result !== (stage==4 ? 1 : 0) ||
                shadow !== (stage==1 ? A : stage==4 ? BAD : B) || active !== (stage<=2 ? A : B))
                $fatal(1,"checkpoint %0d failed",stage);
            reads = 0;
            $display("CFG%0d @%0.3f ns shadow U/V/W=%0d/%0d/%0d active=%0d/%0d/%0d ARR=%0d filter=%0d STATUS=%h SEQ=%0d APPLIED=%0d RESULT=%0d",
                     stage,$realtime,shadow_u,shadow_v,shadow_w,active_u,active_v,active_w,
                     active_arr,active_filter,status,done_seq,applied_seq,cfg_result);
        end
    endtask

    // ICB 正常应答与电机域拒绝非法参数是两种不同结果，分开检查。
    always @(posedge `DEV.clk_bus_i) if (`DEV.rst_bus_ni === 1) begin
        if (cfg_done) dones = dones + 1;
        if (rsp) begin
            if (!pending || icb_err !== 0) $fatal(1,"bad ICB response");
            pending = 0;
            if (is_read) case (tag)
                12'h004: begin status = read_data[7:0]; reads[0] = 1; end
                12'h00c: reads[1] = 1;
                12'h03c: reads[2] = 1;
                12'h040: reads[3] = 1;
            endcase
            else if (tag==12'h02c) checkpoint(data);
        end
        if (cmd) begin
            if (pending || `DEV.icb_cmd_addr_i[31:12] !== 20'h10040 ||
                (wr && (`DEV.icb_cmd_wmask_i !== 4'hf || offset==12'h030)))
                $fatal(1,"unexpected ICB command");
            pending = 1; is_read = rd; tag = offset; data = write_data;
        end
        if (commit) begin
            commits = commits + 1;
            if (`REG.reject_cfg !== 0 || shadow !== (commits==1 ? A : commits==2 ? B : BAD))
                $fatal(1,"incorrect shadow or rejected transfer");
            $display("COMMIT %0d @%0.3f ns",commits,$realtime);
        end
    end
    // 继续观察 80 个 CPU 时钟，确认非法提交不会延迟覆盖活动值。
    initial begin
        wait (stage==4);
        repeat (80) @(negedge `DEV.clk_bus_i);
        if (stage!=4 || applies!=2 || commits!=3 || dones!=3 || active!==B ||
            applied_seq!==2 || cfg_result!==1 || cfg_busy!==0 || pending)
            $fatal(1,"unexpected change after invalid COMMIT");
        $display("PASS: tb_cpu_config commit=3 apply=2 result=INVALID applied_seq=2 outputs=off");
        $finish;
    end
endmodule
`undef CORE
`undef REG
`undef DEV
`default_nettype wire
