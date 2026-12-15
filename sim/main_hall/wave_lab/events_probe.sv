`timescale 1ns/1ps
// Compile as a second root next to tb_e203_events. Nothing here drives the SoC.
// All command/response markers come from real transfers in the host monitor.
`define EP_HOST tb_e203_events.host
`define EP_SYS  `EP_HOST.dut.u_soc.e203_soc_ins.u_e203_subsys_top.u_e203_subsys_main
`define EP_DEV  `EP_SYS.u_e203_subsys_perips.u_bldc
`define EP_PLIC `EP_SYS.u_e203_subsys_plic.u_sirv_plic_top.u_sirv_plic_man
`define EP_EXU  `EP_SYS.u_e203_cpu_top.u_e203_cpu.u_e203_core.u_e203_exu
`define EP_CSR  `EP_EXU.u_e203_exu_csr

module events_probe;
    // The host injects a period pulse into the idle timer, then a 3 ns Break.
    wire        period_event  = `EP_DEV.u_core.period_evt;
    wire        break_pin     = `EP_HOST.break_pin;
    wire        break_latched = `EP_DEV.u_core.trip;
    wire [3:0]  faults        = `EP_DEV.u_core.faults;
    wire [5:0]  outputs       = {`EP_HOST.hi, `EP_HOST.lo};

    // Different lifetimes: PLIC pending is retired by claim, while BLDC
    // pending remains set until the CPU's CLEAR_IRQ reaches the motor domain.
    wire [15:0] pending        = `EP_DEV.u_core.pending;
    wire        irq_motor      = `EP_DEV.irq_motor;
    wire        irq_bus        = `EP_DEV.irq_o;
    wire        plic_pending40 = `EP_PLIC.irq_pend_r[40];
    wire        plic_irq       = `EP_SYS.plic_ext_irq;

    wire        cpu_meie = `EP_CSR.csr_mie[11];
    wire        cpu_mie  = `EP_CSR.status_mie_r;
    reg         trap     = 0;
    wire [31:0] mcause   = `EP_CSR.csr_mcause;
    wire [31:0] mepc     = `EP_CSR.csr_epc_r;

    // claim_id marks the read response. complete_id marks the accepted store.
    // snapshot_pending holds the frozen bus-side snapshot even after clearing.
    wire [31:0] claim_id         = `EP_HOST.claim_id;
    wire [15:0] snapshot_pending = `EP_DEV.s_snap_data[47:32];
    wire [15:0] clear_mask       = `EP_HOST.clear_mask;
    wire        clear_done       = `EP_DEV.s_cmd_done && `EP_DEV.s_cmd_opcode == 3'd2;
    wire [31:0] complete_id      = `EP_HOST.complete_id;
    reg         mret             = 0;
    reg         resume           = 0;

    initial begin
        $dumpfile("events.vcd");
        $dumpvars(1, events_probe);
    end

    // Only the signals above are dumped. The checker samples bus edges and
    // checks the first instruction accepted at the saved PC after each mret.
    initial begin : check_irq
        integer served, step;
        reg [15:0] expected;
        reg [31:0] return_pc;
        served = 0;
        step = 0;
        forever begin
            @(posedge `EP_DEV.clk_bus_i);
            trap <= 0;
            mret <= 0;
            resume <= 0;
            if (`EP_DEV.rst_bus_ni === 1'b1) begin
                if (outputs !== 0 || {`EP_DEV.hi_on_o, `EP_DEV.lo_on_o} !== 0)
                    $fatal(1, "events_probe: drive output active or unknown");
                expected = (served == 0) ? 16'h1 : 16'h4;
                if (`EP_CSR.cmt_cause_ena) begin
                    if (step != 0 || served >= 2 || `EP_CSR.cmt_cause !== 32'h8000_000b ||
                        pending !== expected || {irq_motor,irq_bus,plic_pending40,plic_irq,
                                                cpu_meie,cpu_mie} !== 6'b111111)
                        $fatal(1, "events_probe: unexpected trap or wrong source");
                    return_pc = `EP_CSR.cmt_epc;
                    trap <= 1;
                    step = 1;
                end
                if (claim_id != 0) begin
                    if (step != 1 || claim_id !== 40 || mcause !== 32'h8000_000b ||
                        mepc !== return_pc || cpu_mie !== 0 || plic_pending40 !== 0 ||
                        pending !== expected)
                        $fatal(1, "events_probe: claim did not retire PLIC pending[40]");
                    step = 2;
                end
                // Ignore the startup Hall clear (mask 2), issued before MEIE.
                if (clear_mask != 0 && cpu_meie) begin
                    if (step != 2 || snapshot_pending !== expected || clear_mask !== expected)
                        $fatal(1, "events_probe: CLEAR_IRQ differs from the captured cause");
                    step = 3;
                end
                if (clear_done && cpu_meie) begin
                    if (step != 3 || `EP_DEV.s_cmd_result !== 0 || pending !== 0 ||
                        irq_motor !== 0)
                        $fatal(1, "events_probe: peripheral clear not acknowledged");
                    step = 4;
                end
                if (complete_id != 0) begin
                    if (step != 4 || complete_id !== 40 ||
                        {irq_bus,plic_pending40,plic_irq} !== 0)
                        $fatal(1, "events_probe: bad complete order or ID");
                    step = 5;
                end
                if (`EP_CSR.cmt_mret_ena) begin
                    if (step != 5 || mepc !== return_pc)
                        $fatal(1, "events_probe: unexpected mret");
                    mret <= 1;
                    step = 6;
                end else if (step == 6 && `EP_EXU.alu_cmt_pc_vld &&
                             `EP_EXU.alu_cmt_valid && `EP_EXU.alu_cmt_ready) begin
                    if (`EP_EXU.alu_cmt_pc !== return_pc || {cpu_mie,cpu_meie} !== 2'b11 ||
                        {break_latched,faults} !== ((served == 0) ? 5'b00000 : 5'b10001))
                        $fatal(1, "events_probe: wrong return PC, IRQ enable or Break latch");
                    resume <= 1;
                    served = served + 1;
                    step = 0;
                    $display("events_probe: ISR %0d pending=%04h resume PC=%08h", served,
                             expected, return_pc);
                    if (served == 2)
                        $display("PASS: events_probe two IRQ40 returns, Break latched, outputs off");
                end
            end
        end
    end
endmodule
`undef EP_HOST
`undef EP_SYS
`undef EP_DEV
`undef EP_PLIC
`undef EP_EXU
`undef EP_CSR
