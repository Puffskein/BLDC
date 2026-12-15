`timescale 1ns/1ps
`default_nettype none
// Passive companion to tb_e203_hall. Compile both roots. No DUT or host drives.
// The only stimulus is the original host. The CPU runs the main.c ITCM image.
`define W_MAIN tb_e203_hall.dut.u_soc.e203_soc_ins.u_e203_subsys_top.u_e203_subsys_main
`define W_DEV  `W_MAIN.u_e203_subsys_perips.u_bldc
`define W_REG  `W_DEV.u_regs
`define W_CORE `W_DEV.u_core
`define W_CSR  `W_MAIN.u_e203_cpu_top.u_e203_cpu.u_e203_core.u_e203_exu.u_e203_exu_csr
`define W_EXU  `W_MAIN.u_e203_cpu_top.u_e203_cpu.u_e203_core.u_e203_exu
module cpu_probe;
    // Suppress only the displayed clock transitions during the long PLL wait.
    // The scoreboards below sample unmodified clocks.
    wire rst_bus_n   = `W_DEV.rst_bus_ni;
    wire rst_motor_n = `W_DEV.rst_motor_ni;
    bit trace_bus, trace_motor;
    always @(negedge `W_DEV.clk_bus_i) trace_bus <= rst_bus_n;
    always @(negedge `W_DEV.clk_motor_i) trace_motor <= rst_motor_n;
    wire clk_bus   = trace_bus   && `W_DEV.clk_bus_i;
    wire clk_motor = trace_motor && `W_DEV.clk_motor_i;

    // ICB at the BLDC slave, including the registered tag for each response.
    wire cmd_valid = `W_DEV.icb_cmd_valid_i;
    wire cmd_ready = `W_DEV.icb_cmd_ready_o;
    wire cmd_fire  = cmd_valid && cmd_ready;
    wire cmd_read  = `W_DEV.icb_cmd_read_i;
    wire [31:0] cmd_addr = `W_DEV.icb_cmd_addr_i;
    wire [31:0] cmd_wdata = `W_DEV.icb_cmd_wdata_i;
    wire [3:0] cmd_wmask = `W_DEV.icb_cmd_wmask_i;
    wire rsp_valid = `W_DEV.icb_rsp_valid_o;
    wire rsp_ready = `W_DEV.icb_rsp_ready_i;
    wire rsp_fire  = rsp_valid && rsp_ready;
    wire rsp_err   = `W_DEV.icb_rsp_err_o;
    wire [31:0] rsp_rdata = `W_DEV.icb_rsp_rdata_o;
    reg [31:0] rsp_addr = 0;
    bit rsp_read, outstanding;

    // Bus-side shadows, CDC controls, and actual outputs of motor registers.
    wire [31:0] timing = `W_REG.timing;
    wire [23:0] hall_cfg = `W_REG.hall_cfg;
    wire cfg_commit = `W_REG.commit;
    wire cfg_busy = `W_REG.cfg_busy;
    wire s_cfg_valid = `W_DEV.s_cfg_valid;
    wire m_cfg_valid = `W_DEV.m_cfg_valid;
    wire cfg_apply = `W_CORE.apply;
    wire cfg_done = `W_DEV.s_cfg_done;
    wire [15:0] accept_seq = `W_REG.accept_seq;
    wire [15:0] done_seq = `W_REG.done_seq;
    wire [15:0] applied_seq = `W_REG.applied_seq;
    wire [15:0] active_arr = `W_CORE.active_arr;
    wire [15:0] filter_ticks = `W_CORE.filt_q;
    wire [7:0] hall_mask = `W_CORE.mask_q;
    wire [7:0] flags = `W_REG.flags;
    // STATUS is a read mux, not a stored register. Reconstruct it continuously.
    wire [7:0] status = {`W_REG.irq_i, `W_REG.applied_ok, `W_REG.snap_ok,
                         `W_REG.stopping, `W_REG.snap_busy, `W_REG.cmd_busy,
                         `W_REG.cfg_busy, `W_REG.link_up_i};

    wire snap_req = `W_REG.request;
    wire snap_busy = `W_REG.snap_busy;
    wire s_snap_valid = `W_DEV.s_snap_valid;
    wire s_snap_ready = `W_DEV.s_snap_ready;
    wire m_snap_valid = `W_DEV.m_snap_valid;
    wire m_snap_ready = `W_DEV.m_snap_ready;
    wire m_snap_done = `W_DEV.m_snap_done;
    wire snap_done = `W_DEV.s_snap_done;
    wire snap_ok = `W_REG.snap_ok;
    // Frozen bus-side image and the four values actually taken by the CPU.
    wire [31:0] snap0 = `W_DEV.s_snap_data[31:0];
    wire [31:0] snap1 = {16'b0,`W_DEV.s_snap_data[47:32]};
    wire [31:0] ticks = `W_DEV.s_snap_data[79:48];
    wire [31:0] speed = {30'b0,`W_DEV.s_snap_data[81:80]};
    reg [31:0] read_snap0 = 0, read_snap1 = 0, read_ticks = 0, read_speed = 0;

    wire [2:0] hall_pin = tb_e203_hall.hall;
    wire [2:0] hall = `W_CORE.hall;
    wire [15:0] hall_seq = `W_CORE.hall_seq;
    wire hall_evt = `W_CORE.hall_evt;
    wire [31:0] period_ticks = `W_CORE.ticks;
    wire speed_ok = `W_CORE.speed_ok;
    wire [15:0] pending = `W_CORE.pending;
    wire [15:0] irq_enable = `W_CORE.enable_q;
    wire [15:0] irq_clear = `W_CORE.irq_clear;
    wire irq_motor = `W_DEV.irq_motor;
    wire irq_bus = `W_DEV.irq_o;
    wire plic_ext_irq = `W_MAIN.plic_ext_irq;
    wire trap = `W_CSR.cmt_cause_ena;
    wire [31:0] cause = trap ? `W_CSR.cmt_cause : 32'd0;
    // Existing host markers last one bus cycle after the observed handshake.
    wire [31:0] claim_id = tb_e203_hall.claim_id;
    wire [15:0] clear_mask = tb_e203_hall.clear_mask;
    wire [31:0] complete_id = tb_e203_hall.complete_id;
    wire [31:0] mepc = `W_CSR.csr_epc_r;
    reg [31:0] return_pc = 0;
    reg mret = 0, resume = 0;
    integer mrets=0, resumes=0;

    initial begin
        if (tb_e203_hall.EVENTS) $fatal(1,"cpu_probe expects the Hall firmware");
        $dumpfile("cpu.vcd");
        $dumpvars(1, cpu_probe);
    end

    // Ordered scoreboards. This firmware issues one COMMIT and four snapshots:
    // one at startup, followed by one inside each of the three interrupt handlers.
    integer cfg_step=0, applies=0, commits_done=0;
    integer requests=0, dispatched=0, captures=0, returns=0, done=0, words=0;
    integer traps=0, claims=0, clears=0, completes=0;
    reg [81:0] frozen;
    reg [7:0] sampled_status, sampled_flags;
    bit flags_seen, status_seen, seq_seen, applied_seen;

    always @(posedge `W_DEV.clk_motor_i) if (`W_DEV.rst_m_n === 1'b1) begin
        if (cfg_apply) begin
            if (cfg_step != 3 || applies != 0 ||
                {`W_CORE.arr,`W_CORE.psc,`W_CORE.mask,`W_CORE.filt} !==
                {32'h270f0000,24'h7e0004})
                $fatal(1,"incorrect motor-domain configuration");
            applies = applies + 1;
        end
        if (m_snap_valid && m_snap_ready) begin
            if (dispatched != captures+1 || captures != returns)
                $fatal(1,"motor snapshot without a unique request");
            captures = captures + 1;
        end
        if (m_snap_done) begin
            if (captures != returns+1) $fatal(1,"duplicate motor snapshot");
            returns = returns + 1;
            frozen = `W_DEV.m_snap_data;
            // expected_ticks is independently measured from the external pins.
            if (frozen[15:0] !== returns[15:0] || frozen[18:16] !== hall_pin ||
                frozen[31:19] !== 13'd3 || frozen[47:32] !== 16'h0002 ||
                frozen[79:48] !== tb_e203_hall.expected_ticks ||
                frozen[81:80] !== (returns>=3 ? 2'd1 : 2'd0))
                $fatal(1,"stale/incorrect motor snapshot #%0d: %h",returns,frozen);
        end
    end

    always @(posedge `W_DEV.clk_bus_i) if (rst_bus_n === 1'b1) begin
        if (cfg_done) begin
            if (commits_done || applies != 1 || accept_seq !== 16'd1 ||
                `W_DEV.s_cfg_result !== 4'd0 ||
                {active_arr,filter_ticks,hall_mask} !== {16'd9999,16'd4,8'h7e})
                $fatal(1,"configuration did not take effect");
            commits_done = 1;
            $display("CFG @%0.3f ns applied ARR=%0d filter=%0d mask=%h",
                     $realtime,active_arr,filter_ticks,hall_mask);
        end
        if (s_snap_valid && s_snap_ready) begin
            if (requests != dispatched+1 || snap_busy !== 1 || snap_ok !== 0)
                $fatal(1,"snapshot request bypassed the mailbox");
            dispatched = dispatched + 1;
        end
        if (snap_done) begin
            if (requests != done+1 || returns != requests || snap_busy !== 1 ||
                `W_DEV.s_snap_data !== frozen)
                $fatal(1,"stale or incomplete CDC result");
            done = done + 1;
            $display("SNAP%0d @%0.3f ns done seq=%0d Hall=%b ticks=%0d valid=%b",
                     done,$realtime,snap0[15:0],snap0[18:16],ticks,speed[0]);
        end
        // 从进入中断保存的 PC 开始核对，直到 mret 后第一条提交的指令。
        mret <= 0;
        resume <= 0;
        if (trap) begin
            if (cause !== 32'h8000000b || irq_bus !== 1 || pending !== 16'd2 ||
                traps != completes || resumes != traps ||
                {`W_CSR.csr_mie[11],`W_CSR.status_mie_r,plic_ext_irq} !== 3'b111)
                $fatal(1,"unexpected machine trap");
            return_pc = `W_CSR.cmt_epc;
            traps = traps + 1;
        end
        if (`W_CSR.cmt_mret_ena) begin
            if (traps != mrets+1 || completes != traps || mepc !== return_pc)
                $fatal(1,"mret before COMPLETE or wrong saved PC");
            mrets = mrets + 1;
            mret <= 1;
        end else if (mrets != resumes && `W_EXU.alu_cmt_pc_vld &&
                     `W_EXU.alu_cmt_valid && `W_EXU.alu_cmt_ready) begin
            if (`W_EXU.alu_cmt_pc !== return_pc ||
                {`W_CSR.csr_mie[11],`W_CSR.status_mie_r} !== 2'b11)
                $fatal(1,"wrong resume PC or interrupts not restored");
            resumes = resumes + 1;
            resume <= 1;
            $display("RETURN%0d @%0.3f ns PC=%08h",resumes,$realtime,return_pc);
        end
        if (claim_id != 0) begin
            if (claim_id !== 40 || traps != claims+1) $fatal(1,"claim mismatch");
            claims = claims + 1;
        end
        if (clear_mask != 0) begin
            if (clear_mask !== 2 || words != 4*(clears+1) || clears != claims)
                $fatal(1,"CLEAR_IRQ before all snapshot words were read");
            clears = clears + 1;
        end
        if (complete_id != 0) begin
            if (complete_id !== 40 || claims != completes+1 || clears != claims+1 ||
                irq_bus !== 0 || pending !== 0) $fatal(1,"completion mismatch");
            completes = completes + 1;
        end

        // Consume a response before tracking a simultaneous next command.
        if (rsp_fire) begin
            if (!outstanding || rsp_err !== 0) $fatal(1,"bad response %h",rsp_addr);
            outstanding = 0;
            if (rsp_read) case (rsp_addr[11:0])
                12'h004: begin
                    if (rsp_rdata !== {24'd0,sampled_status}) $fatal(1,"STATUS read");
                    if (flags_seen && sampled_status[5] && !sampled_status[3])
                        status_seen = 1;
                end
                12'h008: begin
                    if (rsp_rdata !== {24'd0,sampled_flags}) $fatal(1,"FLAGS read");
                    if (requests != 0 && done == requests && sampled_flags[2] && !sampled_flags[6])
                        flags_seen = 1;
                end
                12'h03c: begin
                    if (rsp_rdata !== 32'h00010001) $fatal(1,"SEQ read");
                    seq_seen = 1;
                end
                12'h040: begin
                    if (rsp_rdata !== 1) $fatal(1,"APPLIED read");
                    applied_seen = 1;
                end
                12'h044, 12'h048, 12'h04c, 12'h050: begin
                    if (!status_seen || done != requests || words/4+1 != done ||
                        rsp_addr[11:0] != 12'h044 + 4*(words%4) ||
                        `W_DEV.s_snap_data !== frozen || snap_ok !== 1)
                        $fatal(1,"incomplete/duplicate snapshot read at %h",rsp_addr);
                    case (words%4)
                        0: begin
                            if (rsp_rdata !== snap0) $fatal(1,"SNAP0 mismatch");
                            read_snap0 <= rsp_rdata;
                        end
                        1: begin
                            if (rsp_rdata !== snap1) $fatal(1,"SNAP1 mismatch");
                            read_snap1 <= rsp_rdata;
                        end
                        2: begin
                            if (rsp_rdata !== ticks) $fatal(1,"TICKS mismatch");
                            read_ticks <= rsp_rdata;
                        end
                        3: begin
                            if (rsp_rdata !== speed) $fatal(1,"SPEED mismatch");
                            read_speed <= rsp_rdata;
                            $display("READ%0d @%0.3f ns +44=%h +48=%h +4c=%h +50=%h",
                                     done,$realtime,read_snap0,read_snap1,read_ticks,rsp_rdata);
                        end
                    endcase
                    words = words + 1;
                end
            endcase
        end
        if (cmd_fire) begin
            if (outstanding || cmd_addr[31:12] !== 20'h10040)
                $fatal(1,"bad O13 command %h",cmd_addr);
            outstanding = 1;
            rsp_addr <= cmd_addr;
            rsp_read <= cmd_read;
            sampled_status = status;
            sampled_flags = flags;
            if (!cmd_read) begin
                if (cmd_wmask !== 4'hf) $fatal(1,"expected a full store");
                case (cmd_addr[11:0])
                    12'h010: begin
                        if (cfg_step != 0 || cmd_wdata !== 32'h270f0000)
                            $fatal(1,"TIMING write");
                        cfg_step = 1;
                    end
                    12'h024: begin
                        if (cfg_step != 1 || cmd_wdata !== 32'h007e0004)
                            $fatal(1,"HALL_CFG write");
                        cfg_step = 2;
                    end
                    12'h028: begin
                        if (cfg_step != 2 || cmd_wdata !== 1 || cfg_commit !== 1 ||
                            `W_REG.reject_cfg !== 0 || timing !== 32'h270f0000 ||
                            hall_cfg !== 24'h7e0004) $fatal(1,"COMMIT failed");
                        cfg_step = 3;
                        $display("CFG @%0.3f ns COMMIT timing=%h hall_cfg=%h",$realtime,timing,hall_cfg);
                    end
                    12'h034: begin
                        if (!commits_done || !seq_seen || !applied_seen || cfg_busy !== 0 ||
                            {accept_seq,done_seq,applied_seq} !== {3{16'd1}} ||
                            cmd_wdata !== 1 || snap_req !== 1 || `W_REG.reject_snap !== 0 ||
                            flags[6] !== 0 || flags[2] !== 0 || done != requests ||
                            requests != claims || requests >= 4 || words != 4*requests)
                            $fatal(1,"SNAP_REQ sequence/configuration mismatch");
                        flags_seen = 0;
                        status_seen = 0;
                        requests = requests + 1;
                        $display("SNAP%0d @%0.3f ns request",requests,$realtime);
                    end
                    // Testbench finishes on HAL4 *response*. Check at the command
                    // to avoid a final-block race. Require both PASS messages.
                    12'h02c: if (cmd_wdata == 32'h48414c34) begin
                        if (requests != 4 || done != 4 || words != 16 || traps != 3 ||
                            claims != 3 || clears != 4 || completes != 3 || resumes != 3 ||
                            irq_bus !== 0 || pending !== 0 || irq_enable !== 16'h000f)
                            $fatal(1,"missing config, snapshot or interrupt evidence");
                        $display("PASS: cpu_probe cfg=1 seq=1 snapshots=4 words=16 traps=3 claim40=3 clear=4 complete40=3 resume=3");
                    end
                endcase
            end
        end
    end
endmodule
`undef W_CSR
`undef W_EXU
`undef W_CORE
`undef W_REG
`undef W_DEV
`undef W_MAIN
`default_nettype wire
