`timescale 1ns/1ps
`define EMAIN host.dut.u_soc.e203_soc_ins.u_e203_subsys_top.u_e203_subsys_main
`define EBLDC `EMAIN.u_e203_subsys_perips.u_bldc
`define ECSR `EMAIN.u_e203_cpu_top.u_e203_cpu.u_e203_core.u_e203_exu.u_e203_exu_csr
// Same firmware and CPU checks as tb_e203_hall. No motor start. The timer
// event is injected at its output, so this checks delivery rather than PWM.
module tb_e203_events;
    tb_e203_hall #(.EVENTS(1)) host();
    integer period_edges = 0;
    always @(posedge `EBLDC.clk_motor_i)
        if (`EBLDC.u_core.period_evt === 1'b1) period_edges = period_edges + 1;

    task automatic check_idle(input integer n);
        begin
            wait (host.completes == n);
            repeat (128) begin
                @(negedge `EBLDC.clk_bus_i);
                if (`EBLDC.u_core.pending !== 0 || `EBLDC.irq_o !== 0 ||
                    `EMAIN.plic_ext_irq !== 0 || host.traps != n ||
                    host.claims != n || host.clears != n || host.completes != n)
                    $fatal(1,"IRQ still active or repeated after event %0d",n);
                if (`EBLDC.u_core.faults !== (n==2 ? 4'b0001 : 4'b0000))
                    $fatal(1,"unexpected fault latch after event %0d",n);
            end
            if (`ECSR.status_mie_r !== 1 || `ECSR.csr_mie[11] !== 1)
                $fatal(1,"CPU did not return with external interrupts enabled");
        end
    endtask

    initial begin
        // HAL1 is the only marker. The same software waits for a Hall event
        // throughout, but its ISR also services period and break sources.
        wait (host.stage==1 && `ECSR.status_mie_r && `ECSR.csr_mie[11]);
        @(negedge `EBLDC.clk_motor_i);
        if (`EBLDC.u_core.run !== 0 || `EBLDC.u_core.period_evt !== 0)
            $fatal(1,"period test requires an idle timer");
        $display("SIM: injecting one period event at the idle timer output");
        force `EBLDC.u_core.period_evt = 1'b1;
        @(negedge `EBLDC.clk_motor_i);
        release `EBLDC.u_core.period_evt;
        check_idle(1);

        host.stage = 2;
        host.reads = 0;
        $display("SIM: 3 ns active-high break pulse between motor clock edges");
        @(negedge `EBLDC.clk_motor_i);
        #1 host.break_pin = 1;
        #3 host.break_pin = 0;
        check_idle(2);
        if (period_edges != 1 || host.edges != 0 || `EBLDC.u_core.trip !== 1 ||
            `EBLDC.u_core.run !== 0) $fatal(1,"unexpected final state");
        $display("PASS: tb_e203_events injected_period=1 break=1 claim40=2 complete40=2 duplicates=0 break_latched=1 outputs=off");
        $finish;
    end
endmodule
`undef EMAIN
`undef EBLDC
`undef ECSR
