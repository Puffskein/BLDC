`timescale 1ns/1ps
`default_nettype none
module tb_bldc_timer_pwm;
    reg clk=0;
    always #5 clk=~clk;
    reg rst=0, run_en=0, stop=0, apply=0, sync_next=0;
    reg [15:0] psc_next=0, arr_next=0;
    reg [1:0] align_next=0;
    reg [16:0] u_next=0, v_next=0, w_next=0;
    reg [5:0] phase=6'b010101;
    wire [15:0] count, arr;
    wire [1:0] align_mode;
    wire down, step, evt, slot;
    wire [2:0] raw, hi, lo;
    bldc_timer_pwm_harness dut (
        .clk_motor_i(clk), .rst_motor_ni(rst), .run_i(run_en), .stop_i(stop),
        .cfg_apply_i(apply), .psc_next_i(psc_next), .arr_next_i(arr_next),
        .align_next_i(align_next), .ccr_u_next_i(u_next), .ccr_v_next_i(v_next),
        .ccr_w_next_i(w_next), .sync_rect_next_i(sync_next), .phase_cmd_i(phase),
        .count_o(count), .arr_active_o(arr), .align_active_o(align_mode),
        .count_down_o(down), .count_step_o(step), .period_evt_o(evt),
        .update_slot_o(slot), .pwm_raw_o(raw), .hi_req_o(hi), .lo_req_o(lo)
    );

    // Independent model: elapsed clocks within the frame, not an RTL counter copy.
    longint unsigned age=0, frame_clocks, slots, divider, ordinal;
    integer ma=0, mp=0, mm=0, mc[0:2];
    bit ms=0, started=0, stopped_sample=0;
    bit exp_step, exp_slot, exp_evt, exp_down;
    integer exp_count, q;
    reg [2:0] exp_raw, exp_hi, exp_lo;
    longint unsigned checks=0, events=0, steps=0, applications=0;
    integer seed=32'h315ab1dc;
    integer seed_initial, random_junk;

    task automatic dimensions;
        begin
            divider=mp+1;
            slots=(mm==2 && ma>0) ? 2*ma : ma+1;
            frame_clocks=divider*slots;
        end
    endtask
    task automatic before_edge;
        begin
            dimensions();
            exp_step=rst && run_en && !stop && started && ((age+1)%divider==0);
            exp_evt=exp_step && age==frame_clocks-1;
            exp_slot=rst && !stop && (!run_en || !started || exp_evt);
        end
    endtask
    task automatic expected_sample;
        begin
            dimensions();
            ordinal=age/divider;
            exp_down=(mm==1) || (mm==2 && ma>0 && ordinal>=ma);
            if (stopped_sample) begin exp_count=0; exp_down=0; end
            else if (mm==1) exp_count=ma-ordinal;
            else if (mm==2 && ordinal>=ma && ma>0) exp_count=2*ma-ordinal;
            else exp_count=ordinal;
            exp_raw=0; exp_hi=0; exp_lo=0;
            for (q=0;q<3;q=q+1) begin
                // Model PWM by phase intervals, independently of count comparators.
                if (stopped_sample)
                    exp_raw[q]=(mc[q]>0);
                else if (mm==1)
                    exp_raw[q]=(ordinal>=slots-mc[q]);
                else if (mm==2 && ma>0)
                    exp_raw[q]=(ordinal<mc[q]) || (ordinal>=slots-mc[q]);
                else exp_raw[q]=(ordinal<mc[q]);
                if (rst && run_en && !stop) begin
                    case ((phase >> (2*q)) & 3)
                        1: begin exp_hi[q]=exp_raw[q]; exp_lo[q]=ms && !exp_raw[q]; end
                        2: exp_hi[q]=1;
                        3: exp_lo[q]=1;
                    endcase
                end
            end
        end
    endtask
    // One fully checked M clock. Called after previous edge, inputs stable before E.
    task automatic tick;
        begin
            @(negedge clk); #1;
            before_edge();
            if ({step,slot} !== {exp_step,exp_slot})
                $fatal(1,"CHECK pre-edge cycle=%0d age=%0d step/slot=%b%b expected=%b%b", checks,age,step,slot,exp_step,exp_slot);
            if (apply && !stop && rst && !exp_slot)
                $fatal(1,"CONTRACT cfg_apply outside update slot");
            @(posedge clk);
            if (!rst) begin
                ma=0; mp=0; mm=0; ms=0; age=0; started=0; stopped_sample=0;
                for (q=0;q<3;q=q+1) mc[q]=0;
                exp_evt=0;
            end else if (stop) begin
                age=0; started=0; stopped_sample=1; exp_evt=0;
            end else begin
                stopped_sample=0;
                if (apply) begin
                    ma=arr_next; mp=psc_next; mm=align_next; ms=sync_next;
                    mc[0]=u_next; mc[1]=v_next; mc[2]=w_next;
                    age=0; started=run_en; applications=applications+1;
                end else if (!run_en || !started) begin
                    age=0; started=run_en;
                end else age=(age+1)%frame_clocks;
            end
            expected_sample();
            #1;
            checks=checks+1;
            if (exp_step) steps=steps+1;
            if (exp_evt) events=events+1;
            if (count !== exp_count[15:0] || down !== exp_down || evt !== exp_evt ||
                arr !== ma[15:0] || align_mode !== mm[1:0] || raw !== exp_raw || hi !== exp_hi || lo !== exp_lo)
                $fatal(1,"CHECK sample cycle=%0d mode=%0d A=%0d PSC=%0d age=%0d CNT=%0d/%0d down=%b/%b evt=%b/%b raw=%b/%b hi=%b/%b lo=%b/%b ARR=%0d/%0d ALIGN=%0d/%0d",checks,mm,ma,mp,age,count,exp_count,down,exp_down,evt,exp_evt,raw,exp_raw,hi,exp_hi,lo,exp_lo,arr,ma,align_mode,mm);
            if ((hi & lo)!=0) $fatal(1,"CHECK conflicting phase requests");
        end
    endtask
    task automatic clocks(input integer n);
        integer k;
        begin for(k=0;k<n;k=k+1) tick(); end
    endtask
    task automatic configure(input integer m,p,a,u,v,w,s);
        begin
            run_en=0; stop=0; apply=0; tick();
            align_next=m; psc_next=p; arr_next=a; u_next=u; v_next=v; w_next=w; sync_next=s;
            apply=1; tick(); apply=0; tick();
        end
    endtask
    task automatic start_run;
        begin run_en=1; tick(); end
    endtask
    task automatic wait_boundary;
        integer timeout_count;
        begin
            before_edge(); timeout_count=0;
            while (!exp_evt) begin
                tick(); before_edge(); timeout_count=timeout_count+1;
                if(timeout_count>2000000) $fatal(1,"TIMEOUT update boundary");
            end
        end
    endtask
    task automatic boundary_update(input integer p,a,u,v,w);
        begin
            // Freeze next payload before waiting; drive from MODEL, never DUT slot.
            psc_next=p; arr_next=a; u_next=u; v_next=v; w_next=w;
            wait_boundary(); apply=1; tick(); apply=0;
        end
    endtask
    task automatic verify_period;
        longint unsigned length, start_events;
        longint unsigned high_ticks[0:2];
        integer transitions[0:2];
        integer k,j, expected_high;
        reg [2:0] previous;
        begin
            dimensions(); length=frame_clocks; start_events=events;
            if(age!=0) $fatal(1,"TEST must start at frame origin");
            previous=raw;
            for(j=0;j<3;j=j+1) begin high_ticks[j]=0; transitions[j]=0; end
            for(k=0;k<length;k=k+1) begin
                for(j=0;j<3;j=j+1) high_ticks[j]=high_ticks[j]+raw[j];
                tick();
                for(j=0;j<3;j=j+1) if(previous[j]!=raw[j]) transitions[j]=transitions[j]+1;
                previous=raw;
            end
            if(events-start_events!=1 || age!=0) $fatal(1,"CHECK period length");
            for(j=0;j<3;j=j+1) begin
                expected_high=mc[j]*(mp+1)*((mm==2 && ma>0)?2:1);
                if(high_ticks[j]!=expected_high) $fatal(1,"CHECK duty integral");
                if(transitions[j]!=((expected_high==0 || expected_high==length)?0:2))
                    $fatal(1,"CHECK edge count");
            end
        end
    endtask
    integer mode,a,p,limit,r,k,s;
    initial begin
        mc[0]=0; mc[1]=0; mc[2]=0;
        if ($value$plusargs("SEED=%d",seed)) begin end
        seed_initial=seed;
        random_junk=$urandom(seed);
        tick(); tick(); rst=1; tick();
        $display("CASE small values / full duty matrix");
        for(mode=0;mode<3;mode=mode+1) begin
            for(a=0;a<6;a=a+1) begin
                limit=(mode==2 && a>0)?a:a+1;
                for(p=0;p<4;p=p+1) begin
                    for(k=0;k<=limit;k=k+1) begin
                        configure(mode,p,a,0,k,limit,1); start_run();
                        verify_period(); verify_period();
                    end
                end
            end
        end
        $display("CASE defaults / ARR max / PSC max / combined max finite prefix");
        for(mode=0;mode<3;mode=mode+1) begin
            a=(mode==2)?5000:9999; limit=(mode==2)?a:a+1;
            configure(mode,0,a,0,limit/2,limit,0); start_run(); verify_period(); verify_period();
            limit=(mode==2)?65535:65536;
            configure(mode,0,65535,1,limit-1,limit,1); start_run(); verify_period();
            configure(mode,65535,1,0,1,(mode==2)?1:2,1); start_run(); verify_period();
            configure(mode,65535,0,0,1,1,1); start_run(); verify_period();
            configure(mode,65535,65535,0,1,limit,0); start_run(); clocks(131073);
        end
        $display("CASE live update / shorten / lengthen / ARR zero / PSC changes");
        for(mode=0;mode<3;mode=mode+1) begin
            configure(mode,3,9,0,3,9,1); start_run(); clocks(7);
            boundary_update(0,2,1,0,2); verify_period();
            boundary_update(5,17,17,1,0); verify_period();
            boundary_update(2,0,1,0,1); verify_period();
            boundary_update(1,4,0,4,1); verify_period();
            // STOP wins even over an otherwise valid boundary apply.
            wait_boundary(); psc_next=0; arr_next=1; u_next=1; v_next=1; w_next=0;
            apply=1; stop=1; tick(); tick(); apply=0; run_en=0; tick(); stop=0; tick();
            // Restart old config proves BOTH timer and all PWM fields survived STOP.
            start_run(); verify_period();
            run_en=0; tick(); start_run(); verify_period();
            // Stop part way through a divider interval, then restart a full interval.
            clocks(3); stop=1; tick(); run_en=0; stop=0; tick(); start_run(); verify_period();
        end
        $display("CASE all 64 phase commands / both rectification policies");
        for(s=0;s<2;s=s+1) begin
            configure(2,1,3,1,2,3,s); start_run();
            for(k=0;k<64;k=k+1) begin phase=k; clocks(13); end
        end
        phase=6'b010101;
        $display("CASE deterministic random live updates / pauses / resets");
        for(r=0;r<180;r=r+1) begin
            mode=$urandom_range(0,2); a=$urandom_range(0,31); p=$urandom_range(0,7);
            limit=(mode==2 && a>0)?a:a+1;
            configure(mode,p,a,$urandom_range(0,limit),$urandom_range(0,limit),$urandom_range(0,limit),r%2);
            start_run(); verify_period(); clocks($urandom_range(0,13));
            a=$urandom_range(0,31); limit=(mode==2 && a>0)?a:a+1;
            boundary_update($urandom_range(0,7),a,$urandom_range(0,limit),$urandom_range(0,limit),$urandom_range(0,limit));
            verify_period();
            if(r%9==0) begin
                // Async reset between edges must clear requests without another clock.
                #1 rst=0; #1;
                if(hi!==0 || lo!==0 || count!==0 || evt!==0 || step!==0 || slot!==0 || raw!==0)
                    $fatal(1,"CHECK asynchronous reset");
                tick(); run_en=0; rst=1; tick();
            end
        end
        $display("CASE config+START / reset+STOP+apply priority");
        configure(1,3,7,0,1,8,1);
        arr_next=3; psc_next=1; u_next=4; v_next=0; w_next=2;
        run_en=1; apply=1; tick(); apply=0; verify_period();
        rst=0; stop=1; apply=1; tick(); run_en=0; stop=0; apply=0; rst=1; tick();
        $display("PASS: seed=%0d checked_clocks=%0d steps=%0d periods=%0d applies=%0d",seed_initial,checks,steps,events,applications);
        $finish;
    end
    initial begin #100000000; $fatal(1,"TIMEOUT global watchdog"); end
endmodule
`default_nettype wire
