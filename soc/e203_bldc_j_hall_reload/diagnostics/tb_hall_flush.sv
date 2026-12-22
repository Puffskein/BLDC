`timescale 1ns/1ps
`default_nettype none
// Asynchronous reset at a pending Hall publication, no motor edge until
// explicit tick(). H is compiled verbatim apart from a module rename.
module tb_hall_flush;
    reg m=0, rst_n=1, load=0;
    reg [2:0] hall=1;
    reg [7:0] mask=8'h7e;
    reg [15:0] taps=0;
    wire [2:0] code,old_code;
    wire [15:0] seq,old_seq;
    wire valid,legal,evt,invalid,change,dirty,raw,after_edge;
    wire h_valid,h_legal,h_evt,h_invalid,h_change,h_dirty,h_raw,h_after;
    bldc_hall #(.CFG_PRECHECKED(1)) j(m,rst_n,hall,load,taps,mask,
        code,valid,legal,evt,seq,invalid,change,dirty,raw,after_edge);
    bldc_hall_ref #(.CFG_PRECHECKED(1)) h(m,rst_n,hall,load,taps,mask,
        old_code,h_valid,h_legal,h_evt,old_seq,h_invalid,h_change,h_dirty,h_raw,h_after);
    integer ticks=0,checks=0,flushes=0,publishes=0,n,i,a,b;
    reg [15:0] sample_n[0:5];
    task automatic verify;
        begin
            if({code,valid,legal,evt,seq,invalid,change,dirty,raw,after_edge,j.ready}
             !=={old_code,h_valid,h_legal,h_evt,old_seq,h_invalid,h_change,h_dirty,h_raw,h_after,h.ready})
                $fatal(1,"Hall behavior differs from H at %t",$time);
            if((!rst_n || !j.filled_q[1] || load) && {change,j.ready}!==0)
                $fatal(1,"invalid early Hall publication");
            if(!rst_n && {code,seq,valid,legal,evt,invalid,change,after_edge,j.filled_q}!==0)
                $fatal(1,"asynchronous Hall flush failed");
            checks=checks+1;
        end
    endtask
    task automatic tick;
        begin
            #1; verify(); #4; m=1; #0.001; verify(); #4.999; m=0;
            ticks=ticks+1;
        end
    endtask
    task automatic reset_stopped;
        begin
            #0.025; rst_n=0; #0.001; verify(); #20; verify();
            rst_n=1; #13; verify(); flushes=flushes+1;
            if({valid,legal,change,j.ready,j.filled_q}!==0) $fatal(1,"recovered without clock");
        end
    endtask
    task automatic fill;
        begin
            load=1;tick();load=0;
            if(j.filled_q!==0 || valid!==0) $fatal(1,"load did not flush");
            tick();
            if(j.filled_q!==1 || change!==0) $fatal(1,"first sample");
            tick();
            if(j.filled_q!==3) $fatal(1,"second sample");
            for(i=1;i<(taps>0?taps:1);i=i+1) begin
                if(change || evt) $fatal(1,"premature filter decision");
                tick();
            end
            if(change!==1 || after_edge!==mask[hall] || valid!==0)
                $fatal(1,"missing pending sample");
        end
    endtask
    initial begin
        sample_n[0]=0;sample_n[1]=1;sample_n[2]=2;sample_n[3]=3;sample_n[4]=4;sample_n[5]=17;
        for(n=0;n<6;n=n+1) for(a=0;a<8;a=a+1) for(b=0;b<8;b=b+1) begin
            reset_stopped();
            taps=sample_n[n];hall=a;mask=8'h7e;
            fill();
            // Cancel exactly the pending sample by a reconfiguration.
            hall=b;mask=8'ha5;fill();
            if(seq!==0) $fatal(1,"discarded change leaked into sequence");
            reset_stopped();
            // Cancel the same publication asynchronously, then start fresh.
            hall=a;mask=8'h7e;fill();tick();
            if(seq!==1 || !valid || !evt || code!==hall || legal!==mask[hall])
                $fatal(1,"incorrect first sample after reset");
            tick();if(evt || seq!==1) $fatal(1,"duplicate publication");
            publishes=publishes+1;
        end
        $display("PASS HALL_RESET ticks=%0d checks=%0d flushes=%0d published=%0d",ticks,checks,flushes,publishes);
        $finish;
    end
endmodule
`default_nettype wire
