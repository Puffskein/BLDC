`timescale 1ns/1ps
`default_nettype none
// 100 MHz，每拍 10 ns。运行示例：vvp hall.vvp +gap=100 +filter=4
// gap 是两次输入跳变之间的拍数。filter 是确认一个新编码所需的连续采样数。
// 六步顺序和合法码掩码只用于这组仿真，实际电机的位置映射需要另行确认。
module tb_hall_lab;
    localparam integer TIMEOUT_TICKS = 512;  // 仿真缩短至 5.12 us
    reg clk_motor = 0, rst_motor_n = 0, cfg_apply = 0;
    always #5 clk_motor = ~clk_motor;
    reg [3:0] stage = 0;
    reg [15:0] gap_ticks, filter_ticks;
    wire [7:0] valid_mask = 8'h7e;
    reg [2:0] hall_raw = 3'b001;
    wire [2:0] hall_state;
    wire sample_valid, code_valid, hall_evt, hall_invalid;
    wire [15:0] hall_seq;
    wire [31:0] period_ticks;
    wire speed_valid, speed_timeout;

    bldc_hall u_hall (
        .clk_motor_i(clk_motor), .rst_motor_ni(rst_motor_n),
        .hall_async_i(hall_raw), .cfg_apply_i(cfg_apply),
        .filter_ticks_next_i(filter_ticks), .valid_mask_next_i(valid_mask),
        .hall_state_o(hall_state), .hall_sample_valid_o(sample_valid),
        .hall_code_valid_o(code_valid), .hall_update_evt_o(hall_evt),
        .hall_seq_o(hall_seq), .hall_invalid_o(hall_invalid), .hall_change_now_o()
    );
    bldc_speed #(.TIMEOUT_TICKS(TIMEOUT_TICKS)) u_speed (
        .clk_motor_i(clk_motor), .rst_motor_ni(rst_motor_n),
        .clear_i(cfg_apply), .hall_update_evt_i(hall_evt),
        .hall_code_valid_i(code_valid), .period_ticks_o(period_ticks),
        .valid_o(speed_valid), .timeout_o(speed_timeout)
    );
    // 这两个别名只用于观察同步和滤波。自检独立使用输入序列、间隔和配置值。
    wire [2:0] hall_sync = u_hall.hall_sync_q;
    wire [15:0] stable_count = u_hall.consecutive_q;

    integer gap_arg, filter_arg, latency;
    reg [2:0] expected_state = 0;
    reg [15:0] expected_seq = 0;
    reg [31:0] expected_ticks = 0;
    reg expected_evt = 0, expected_timeout = 0;
    time edge_ns;

    // 每个上升沿后核对结果，包括预期应保持不变的所有拍。
    // 任务返回时停在下降沿，给下一次修改输入留出半拍。
    task automatic step(input integer count);
        reg sampled, legal;
        begin
            if (count < 0) $fatal(1,"negative hold time");
            repeat (count) begin
                @(posedge clk_motor);
                edge_ns = $time;
                #1;
                sampled = expected_seq != 0;
                legal = sampled && expected_state != 3'b000 && expected_state != 3'b111;
                if ({hall_evt,hall_seq,hall_state,sample_valid,code_valid,hall_invalid} !==
                    {expected_evt,expected_seq,expected_state,sampled,legal,sampled && !legal})
                    $fatal(1,"%0d ns stage=%0d raw=%b state=%b seq=%0d evt=%b sample=%b legal=%b invalid=%b (expected state=%b seq=%0d evt=%b)",
                           edge_ns,stage,hall_raw,hall_state,hall_seq,hall_evt,sample_valid,
                           code_valid,hall_invalid,expected_state,expected_seq,expected_evt);
                if ({speed_valid,speed_timeout,period_ticks} !==
                    {expected_ticks != 0,expected_timeout,expected_ticks})
                    $fatal(1,"%0d ns stage=%0d speed_valid=%b timeout=%b ticks=%0d (expected timeout=%b ticks=%0d)",
                           edge_ns,stage,speed_valid,speed_timeout,period_ticks,
                           expected_timeout,expected_ticks);
                expected_evt = 0;
                @(negedge clk_motor);
            end
        end
    endtask

    // 新输入通过两级同步，再连续稳定 filter_ticks 拍，最后一拍产生 hall_evt。
    // 测速模块在下一拍读取该事件。因此这个任务共走 filter_ticks + 3 拍。
    task automatic present(input [2:0] code, input [31:0] measured_gap);
        time input_ns, event_ns;
        begin
            hall_raw = code;
            input_ns = $time;
            step(filter_ticks + 1);
            expected_state = code;
            expected_seq = expected_seq + 1'b1;
            expected_evt = 1;
            step(1);
            event_ns = edge_ns;
            expected_ticks = measured_gap;
            expected_timeout = 0;
            step(1);
            $display("stage=%0d raw@%0d ns=%b  evt@%0d ns seq=%0d state=%b invalid=%b  speed@%0d ns ticks=%0d valid=%b timeout=%b",
                     stage,input_ns,code,event_ns,hall_seq,hall_state,hall_invalid,
                     edge_ns,period_ticks,speed_valid,speed_timeout);
        end
    endtask

    // 在间隔中扣掉上一个 present 已经过的拍数，保证原始输入间距准确。
    task automatic after_gap(input integer interval, input [2:0] code,
                             input [31:0] measured_gap);
        begin
            step(interval - latency);
            present(code, measured_gap);
        end
    endtask

    initial begin
        if (!$value$plusargs("gap=%d",gap_arg)) gap_arg = 100;
        if (!$value$plusargs("filter=%d",filter_arg)) filter_arg = 4;
        if (^gap_arg === 1'bx || gap_arg < 32 || gap_arg > 240)
            $fatal(1,"use +gap=32..240 ticks");
        if (^filter_arg === 1'bx || filter_arg < 2 || filter_arg > 16)
            $fatal(1,"use +filter=2..16 ticks");
        gap_ticks = gap_arg;
        filter_ticks = filter_arg;
        latency = filter_arg + 3;
        $dumpfile("hall.vcd");
        $dumpvars(0, stage,clk_motor,rst_motor_n,cfg_apply,gap_ticks,filter_ticks,
                  valid_mask,hall_raw,hall_sync,stable_count,hall_state,sample_valid,
                  code_valid,hall_evt,hall_seq,hall_invalid,period_ticks,speed_valid,speed_timeout);
        $display("100 MHz, 10 ns/tick, gap=%0d slow_gap=%0d filter=%0d mask=%h simulation_timeout=%0d",
                 gap_ticks,2*gap_ticks,filter_ticks,valid_mask,TIMEOUT_TICKS);

        // 0. 初次稳定采样只确定位置，不能由此估算转速。
        step(3);
        rst_motor_n = 1;
        step(2);
        cfg_apply = 1;
        step(1);
        cfg_apply = 0;
        present(3'b001,0);

        // 1. 毛刺比滤波门限少一拍，不能更新相位、序号或测速。
        stage = 1;
        $display("stage=1 glitch@%0d ns raw=111 width=%0d ticks",$time,filter_ticks-1);
        hall_raw = 3'b111;
        step(filter_ticks-1);
        hall_raw = 3'b001;
        step(filter_ticks+3);
        $display("stage=1 rejected@%0d ns state=%b seq=%0d evt=%b",edge_ns,hall_state,hall_seq,hall_evt);
        step(gap_ticks);

        // 2. 六次真实跳变。第二次跳变才有完整间隔，中间两步间隔加倍。
        stage = 2;
        present(3'b011,0);
        after_gap(gap_ticks,3'b010,gap_ticks);
        after_gap(gap_ticks,3'b110,gap_ticks);
        after_gap(2*gap_ticks,3'b100,2*gap_ticks);
        after_gap(2*gap_ticks,3'b101,2*gap_ticks);
        after_gap(gap_ticks,3'b001,gap_ticks);

        // 3. 持续的 000 会被采样，但不在合法码集合内，测速历史随即失效。
        step(gap_ticks-latency);
        stage = 3;
        present(3'b000,0);

        // 4. 从非法码恢复，先重新确定位置，再积累两次跳变。
        step(gap_ticks-latency);
        stage = 4;
        present(3'b001,0);
        after_gap(gap_ticks,3'b011,0);
        after_gap(gap_ticks,3'b010,gap_ticks);

        // 5. 位置保持不变。第 511 拍仍有效，第 512 拍超时并清零旧间隔。
        stage = 5;
        step(TIMEOUT_TICKS-1);
        expected_timeout = 1;
        expected_ticks = 0;
        step(1);
        $display("stage=5 timeout@%0d ns state=%b seq=%0d ticks=%0d valid=%b timeout=%b",
                 edge_ns,hall_state,hall_seq,period_ticks,speed_valid,speed_timeout);
        step(gap_ticks);

        // 6. 超时后第一次跳变只重建时间戳，第二次才恢复有效间隔。
        stage = 6;
        present(3'b110,0);
        after_gap(gap_ticks,3'b100,gap_ticks);
        step(16);
        if (hall_seq !== 16'd13) $fatal(1,"unexpected final Hall sequence");
        $display("PASS: tb_hall_lab gap=%0d filter=%0d seq=%0d end=%0d ns",
                 gap_ticks,filter_ticks,hall_seq,$time);
        $finish;
    end
endmodule
`default_nettype wire
