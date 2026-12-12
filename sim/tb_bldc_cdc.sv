`timescale 1ns/1ps
module tb_bldc_cdc;
    parameter integer DT_W = 12;
    localparam CFG_W = 110 + DT_W;
    reg bclk=0, mclk=0, brst=0, mrst=0, safe_n=0;
    reg b_run=1, m_run=1;
    integer b_half=27778, m_half=5000, phase=1700;
    wire breset, mreset, bup, mup;
    initial begin
        if ($value$plusargs("B_HALF_PS=%d",b_half)) begin end
        forever begin #(b_half*0.001); if(b_run) bclk=~bclk; end
    end
    initial begin
        if ($value$plusargs("M_HALF_PS=%d",m_half)) begin end
        if ($value$plusargs("PHASE_PS=%d",phase)) begin end
        #(phase*0.001);
        forever begin #(m_half*0.001); if(m_run) mclk=~mclk; end
    end
    reg cv=0, kv=0, sv=0, stop=0;
    wire cr, kr, sr, cd, kd, sd, stop_ack;
    reg [CFG_W-1:0] cfg=0, shadow=0;
    reg [2:0] op=0;
    reg [31:0] arg=0;
    wire [3:0] cres, kres;
    wire [47:0] snap;
    wire mcv, mkv, msv, mstop;
    reg mcr=0, mkr=0, msr=0, mcd=0, mkd=0, msd=0, mack=0;
    wire [CFG_W-1:0] mcfg;
    wire [2:0] mop;
    wire [31:0] marg;
    reg [3:0] mcres=0, mkres=0;
    reg [47:0] msnap=0;
    bldc_cdc #(.DT_W(DT_W)) dut (
        .clk_bus_i(bclk), .rst_bus_ni(brst), .clk_motor_i(mclk), .rst_motor_ni(mrst),
        .safe_async_ni(safe_n), .rst_bus_link_no(breset), .rst_motor_link_no(mreset),
        .s_link_up_o(bup), .m_link_up_o(mup),
        .s_cfg_valid_i(cv), .s_cfg_ready_o(cr), .s_cfg_data_i(cfg), .s_cfg_done_o(cd), .s_cfg_result_o(cres),
        .m_cfg_valid_o(mcv), .m_cfg_ready_i(mcr), .m_cfg_data_o(mcfg), .m_cfg_done_i(mcd), .m_cfg_result_i(mcres),
        .s_cmd_valid_i(kv), .s_cmd_ready_o(kr), .s_cmd_opcode_i(op), .s_cmd_arg_i(arg),
        .s_cmd_done_o(kd), .s_cmd_result_o(kres),
        .m_cmd_valid_o(mkv), .m_cmd_ready_i(mkr), .m_cmd_opcode_o(mop), .m_cmd_arg_o(marg),
        .m_cmd_done_i(mkd), .m_cmd_result_i(mkres),
        .s_stop_req_i(stop), .s_stop_ack_o(stop_ack), .m_stop_req_o(mstop), .m_stop_ack_i(mack),
        .s_snap_valid_i(sv), .s_snap_ready_o(sr), .s_snap_done_o(sd), .s_snap_data_o(snap),
        .m_snap_valid_o(msv), .m_snap_ready_i(msr), .m_snap_done_i(msd), .m_snap_data_i(msnap)
    );
    integer checks=0, accepted=0, completed=0, cancelled=0, delivered=0;
    integer cfg_delivered=0, cmd_delivered=0, snap_delivered=0;
    integer cfg_serial=0, cmd_serial=0, snap_serial=0;
    integer cfg_seen=0, cmd_seen=0, snap_seen=0;
    reg [2:0] outstanding=0, executed=0;
    reg [CFG_W-1:0] expected_cfg=0;
    reg [34:0] expected_cmd=0;
    reg [47:0] expected_snap=0;
    reg [3:0] expected_cres=0, expected_kres=0;
    reg [2:0] previous_done=0;
    reg [47:0] previous_snap=0;
    integer groups=0;
    task check(input bit ok, input string message);
        begin checks=checks+1; if(!ok) $fatal(1,"FAIL group=%0d: %s t=%0t",groups,message,$time); end
    endtask
    task group(input string name);
        begin groups=groups+1; $display("TEST %0d: %s",groups,name); end
    endtask

    // Scoreboard compares external handshakes, never internal req/ack values.
    always @(posedge bclk or negedge breset) begin
        if (!breset) begin
            cancelled=cancelled+outstanding[0]+outstanding[1]+outstanding[2];
            outstanding=0; previous_done=0; previous_snap=0;
        end else begin
            check(!((previous_done & {sd,kd,cd}) != 0), "completion must be one local pulse");
            if (cv && cr) begin
                check(!outstanding[0],"one configuration outstanding");
                expected_cfg=cfg; outstanding[0]=1; accepted=accepted+1; cfg_serial=cfg_serial+1;
            end
            if (kv && kr) begin
                check(!outstanding[1],"one command outstanding");
                expected_cmd={op,arg}; outstanding[1]=1; accepted=accepted+1; cmd_serial=cmd_serial+1;
            end
            if (sv && sr) begin
                check(!outstanding[2],"one snapshot outstanding");
                outstanding[2]=1; accepted=accepted+1; snap_serial=snap_serial+1;
            end
            if (outstanding[0]) check(cfg===expected_cfg,"source must keep frozen config until done");
            if (outstanding[1]) check({op,arg}===expected_cmd,"source must keep command until done");
            if (cd) begin
                check(outstanding[0] && executed[0],"no stale/unsolicited config completion");
                check(cres===expected_cres,"config result ordered and intact");
                outstanding[0]=0; completed=completed+1;
            end
            if (kd) begin
                check(outstanding[1] && executed[1],"no stale/unsolicited command completion");
                check(kres===expected_kres,"command result ordered and intact");
                outstanding[1]=0; completed=completed+1;
            end
            if (sd) begin
                check(outstanding[2] && executed[2],"no stale/unsolicited snapshot completion");
                check(snap===expected_snap,"snapshot must be one coherent word");
                previous_snap=snap; outstanding[2]=0; completed=completed+1;
            end
            previous_done={sd,kd,cd};
        end
    end
    always @(posedge mclk or negedge mreset) begin
        if(!mreset) executed=0;
        else begin
            if (mcv && mcr) begin
                check(outstanding[0],"config cannot arrive without source acceptance");
                check(cfg_seen!=cfg_serial,"no duplicate config delivery"); cfg_seen=cfg_serial;
                check(mcfg===expected_cfg,"all config bits coherent");
                executed[0]=1; delivered=delivered+1; cfg_delivered=cfg_delivered+1;
            end
            if (mkv && mkr) begin
                check(outstanding[1],"command cannot arrive without source acceptance");
                check(cmd_seen!=cmd_serial,"no duplicate command delivery"); cmd_seen=cmd_serial;
                check({mop,marg}===expected_cmd,"opcode and argument coherent");
                executed[1]=1; delivered=delivered+1; cmd_delivered=cmd_delivered+1;
            end
            if (msv && msr) begin
                check(outstanding[2],"snapshot cannot arrive without source acceptance");
                check(snap_seen!=snap_serial,"no duplicate snapshot delivery"); snap_seen=snap_serial;
                executed[2]=1; delivered=delivered+1; snap_delivered=snap_delivered+1;
            end
        end
    end
    // All endpoint OWNERS reset with the escalated peripheral resets.
    always @(negedge breset) begin cv=0; kv=0; sv=0; stop=0; cfg=0; op=0; arg=0; end
    always @(negedge mreset) begin mcr=0; mkr=0; msr=0; mcd=0; mkd=0; msd=0; mack=0; mcres=0; mkres=0; msnap=0; end

    task wait_link;
        begin wait(bup && mup); repeat(3) @(negedge bclk); end
    endtask
    task send_cfg(input integer tag);
        integer j;
        begin
            @(negedge bclk); while(!cr) @(negedge bclk);
            // Covers all bits, including a second DT_W elaboration.
            for(j=0;j<CFG_W;j=j+1) cfg[j]=((j*13+tag*7)%19)<9;
            cv=1; @(posedge bclk); @(negedge bclk); cv=0;
        end
    endtask
    task send_cmd(input [2:0] opcode, input [31:0] argument);
        begin
            @(negedge bclk); while(!kr) @(negedge bclk);
            op=opcode; arg=argument; kv=1;
            @(posedge bclk); @(negedge bclk); kv=0;
        end
    endtask
    task send_snap;
        begin
            @(negedge bclk); while(!sr) @(negedge bclk);
            sv=1; @(posedge bclk); @(negedge bclk); sv=0;
        end
    endtask
    task finish_cfg(input integer delay_cycles, input [3:0] result);
        begin
            @(negedge mclk); mcr=1;
            do @(posedge mclk); while(!mcv);
            @(negedge mclk); mcr=0;
            repeat(delay_cycles) @(negedge mclk);
            mcres=result; expected_cres=result; mcd=1;
            @(negedge mclk); mcd=0;
        end
    endtask
    task finish_cmd(input integer delay_cycles, input [3:0] result);
        begin
            @(negedge mclk); mkr=1;
            do @(posedge mclk); while(!mkv);
            @(negedge mclk); mkr=0;
            repeat(delay_cycles) @(negedge mclk);
            mkres=result; expected_kres=result; mkd=1;
            @(negedge mclk); mkd=0;
        end
    endtask
    task finish_snap(input [47:0] value);
        begin
            @(negedge mclk); msr=1;
            do @(posedge mclk); while(!msv);
            @(negedge mclk); msr=0;
            msnap=value; expected_snap=value; msd=1;
            @(negedge mclk); msd=0;
        end
    endtask
    task wait_all;
        begin wait(outstanding==0); repeat(3) @(negedge bclk); end
    endtask
    task pulse_reset(input integer which);
        begin
            #1.123;
            case(which) 0:brst=0; 1:mrst=0; 2:safe_n=0; endcase
            #0.001; check(!breset && !mreset,"either reset must asynchronously assert both endpoint resets");
            #(4*b_half*0.001);
            case(which) 0:brst=1; 1:mrst=1; 2:safe_n=1; endcase
            wait_link;
            check(outstanding==0 && !cd && !kd && !sd,"reset flushes without fake completion");
        end
    endtask
    integer i, before_count, mutation;
    reg [31:0] read_low;
    reg [15:0] read_high;
    initial begin
        if ($value$plusargs("MUTATE_SOURCE=%d",mutation)) begin end else mutation=0;
        group("reset startup and link qualification");
        #103.127; brst=1; mrst=1; safe_n=1;
        wait_link; check(cr && kr && sr,"empty channels ready");

        group("destination backpressure, busy source and editable shadow");
        send_cfg(1); wait(mcv);
        before_count=cfg_delivered;
        repeat(10) begin
            @(negedge bclk); shadow=~shadow; cv=1;
            check(!cr,"busy channel rejects second acceptance");
            check(mcfg===expected_cfg,"shadow changes cannot affect frozen payload");
        end
        cv=0;
        if(mutation!=0) cfg=~cfg; // Negative test: contract monitor must reject this.
        fork finish_cfg(7,4'h0); begin wait(cd); end join
        wait_all; check(cfg_delivered==before_count+1,"held valid produces exactly one destination delivery");

        group("consecutive ordered submissions and delayed completion");
        for(i=0;i<24;i=i+1) begin
            fork send_cfg(i+2); finish_cfg(i%7,i%9); join
            wait_all;
        end

        group("repeated identical clear commands are distinct transactions");
        before_count=cmd_delivered;
        repeat(2) begin
            fork send_cmd(3'd2,32'h0000_0042); finish_cmd(3,0); join
            wait_all;
        end
        check(cmd_delivered==before_count+2,"two clear writes execute twice, no replay");

        group("concurrent config, command, coherent snapshot and two software reads");
        fork
            send_cfg(91); finish_cfg(19,0);
            send_cmd(3'd1,32'h01ab_cdef); finish_cmd(5,4'h8);
            send_snap; finish_snap(48'h007f_0d7a_1357);
        join
        wait_all;
        read_low=snap[31:0]; repeat(5) @(negedge bclk); read_high=snap[47:32];
        check({read_high,read_low}===48'h007f_0d7a_1357,"two reads see same completed snapshot");

        group("STOP independent of blocked config/command; drain ABORTED before release");
        send_cfg(101); send_cmd(0,0);
        @(negedge bclk); stop=1;
        wait(mstop); check(!cr && !kr,"STOP blocks NEW config/command");
        @(negedge mclk); mack=1; // Stub core already made its outputs safe.
        wait(stop_ack);
        check(outstanding[0] && outstanding[1],"STOP acknowledgement must not erase pending mailboxes");
        fork finish_cfg(2,4'h4); finish_cmd(1,4'h4); send_snap; finish_snap(48'h0004_0800_0001); join
        wait_all;
        @(negedge bclk); stop=0; wait(!mstop);
        @(negedge mclk); mack=0; wait(!stop_ack);
        repeat(5) @(negedge bclk); check(cr && kr,"STOP handshake recovered");

        group("single-end reset before destination accepts");
        send_cfg(111); wait(mcv); pulse_reset(0);
        send_cmd(1,32'h0022_3311); wait(mkv); pulse_reset(1);

        group("single-end reset during destination execution");
        send_cfg(112);
        @(negedge mclk); mcr=1; do @(posedge mclk); while(!mcv);
        @(negedge mclk); mcr=0; pulse_reset(1);

        group("reset during completion crossing and handshake cleanup");
        fork send_cfg(113); finish_cfg(0,4'h7); join
        pulse_reset(0);
        fork send_cfg(114); finish_cfg(0,4'h0); join
        // White-box phase selection only for fault injection, never scoreboard.
        wait(dut.u_cfg.state_q==2); pulse_reset(1);

        group("stopped motor clock, asynchronous safety reset and restart qualification");
        @(negedge mclk); m_run=0;
        send_cfg(115);
        #1.037; safe_n=0;
        #0.001; check(!mreset && !breset,"reset assertion cannot depend on stopped motor clock");
        repeat(4) @(negedge bclk); safe_n=1;
        repeat(10) @(negedge bclk); check(!bup && !mup && !cr,"no readiness without remote clock recovery");
        m_run=1; wait_link;

        group("stopped source clock retains return result until it resumes");
        send_cmd(2,32'h0000_0002);
        @(negedge bclk); b_run=0;
        finish_cmd(2,0);
        repeat(25) @(negedge mclk); check(outstanding[1],"completion waits while source clock stopped");
        b_run=1; wait_all;

        group("fresh requests after resets, no stale completions, idle stability");
        fork send_cfg(200); finish_cfg(0,0); send_cmd(4,32'h7f); finish_cmd(0,0); send_snap; finish_snap(48'h1234_5678_9abc); join
        wait_all; repeat(20) @(negedge bclk);
        check(snap===48'h1234_5678_9abc,"returned payload remains stable while idle");

        group("destination completes on acceptance; idle done cannot create a reply");
        @(negedge mclk); mkd=1;
        @(negedge mclk); mkd=0;
        repeat(6) @(negedge bclk); check(!kd,"unsolicited destination done ignored");
        fork
            send_cmd(2,32'h0000_0001);
            begin
                wait(mkv); @(negedge mclk);
                mkr=1; mkd=1; mkres=0; expected_kres=0;
                @(negedge mclk); mkr=0; mkd=0;
            end
        join
        wait_all;
        check(accepted==completed+cancelled,"accepted = completed + reset-cancelled");
        check(delivered<=accepted,"destination has no duplicate transaction");
        $display("PASS: tb_bldc_cdc groups=%0d checks=%0d accepted=%0d completed=%0d cancelled=%0d delivered=%0d DT_W=%0d",groups,checks,accepted,completed,cancelled,delivered,DT_W);
        $finish;
    end
    initial begin #20000000; $fatal(1,"global timeout group=%0d",groups); end
endmodule
