`timescale 1ns/1ps
`default_nettype none
module tb_hall_qualify;
    `include "master.svh"
    `define CORE dut.u_core
    integer trials=0;
    task automatic trial(input [2:0] code,input integer delay_ps);
        integer n;
        reg [15:0] old_seq;
        begin
            hall=1; boot(); command(CLEAR_FAULT,1,0); defaults(); commit_cfg(0); start_uv();
            old_seq=`CORE.seq;
            @(negedge m); #(delay_ps*0.001); hall=code;
            // With N=4 the first two edges synchronize; six is the
            // publication edge. Earlier highs between edges are not votes.
            for(n=1;n<=6;n=n+1) begin
                @(posedge m);
                if(`CORE.hall_update!==(n==6) || `CORE.valid_after_edge!==(n!=6))
                    $fatal(1,"decision code=%b n=%0d",code,n);
                #0.1;
                if(n<6 && (`CORE.hall!==1 || `CORE.seq!==old_seq ||
                   `CORE.fault_q!==0 || `CORE.running!==1 || {hi,lo}!==6'b001010))
                    $fatal(1,"early effect code=%b n=%0d",code,n);
            end
            if(`CORE.hall!==code || `CORE.seq!==(old_seq+1'b1) ||
               `CORE.hall_evt!==1 || `CORE.running!==0 || `CORE.fault_q!==2 ||
               `CORE.phase_valid_q!==0 || {hi,lo}!==0)
                $fatal(1,"failed same-edge shutdown");
            hall=1;
            repeat(30) begin @(negedge m);
                if(`CORE.running!==0 || `CORE.fault_q[1]!==1 || {hi,lo}!==0)
                    $fatal(1,"automatic restart after invalid Hall");
            end
            if(`CORE.hall!==1) $fatal(1,"no recovery sample");
            finish_test(); trials=trials+1;
        end
    endtask
    initial begin
        trial(0,1); trial(0,900); trial(0,4999);
        trial(7,1); trial(7,900); trial(7,4999);
        $display("PASS: invalid Hall qualified trials=%0d N=4 publish=6 no restart",trials);
        $finish;
    end
    `undef CORE
endmodule
`default_nettype wire
