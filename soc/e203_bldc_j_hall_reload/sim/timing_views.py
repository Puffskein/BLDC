"""Derive zoom windows and markers from the recorded events, never from ideal clocks."""
from html import escape
from math import log2
from pathlib import Path
from wave_svg import read_vcd, render


def draw(out, cpu=False):
    out = Path(out)
    pages = []
    def view(stem, title, note, sigs, events, before, after, soc=False, cmd=False, hall=None):
        vcd = out / ("soc/cpu_irq.vcd" if soc else "timing.vcd")
        top = "tb_soc_bldc" if soc else "tb_timing"
        if cmd:
            vcd = out / "cmd.vcd"
            top = "tb_cmd_format"
        if hall:
            vcd = out / (hall + ".vcd")
            top = "tb_" + hall
        rows = [(s, label, fmt[0] if fmt else "bin") for s, label, *fmt in sigs]
        data = read_vcd(vcd, {s for s, _, _ in rows} | {s for s, *_ in events})
        marks, previous = [], 0
        for name, value, label in events:
            ts = [t for t,v in data[name][1] if t>previous and set(v) <= {"0","1"} and int(v,2)==value]
            if not ts:
                raise ValueError(f"{stem}: no {name}={value} after {previous} ps")
            previous = ts[-1] if name=="mrst" else ts[0]
            marks.append((previous,label))
        start = max(0,marks[0][0]-before*1000)
        end = marks[-1][0]+after*1000
        render(vcd,out/(stem+".svg"),title,note,start,end,rows,marks)
        rel = vcd.relative_to(out).as_posix()
        times = [str(t) for t,_ in marks]
        times += ["-1"] * (26-len(times))
        lines = ["[*] GTKWave Analyzer", f'[dumpfile] "{rel}"', f"[timestart] {start}",
                 "[size] 1420 880","[pos] -1 -1",
                 f"*{-log2((end-start)/4):.6f} -1 "+" ".join(times),
                 "[sst_width] 145","[signals_width] 295","[sst_expanded] 0"]
        for name,_,fmt in rows:
            width=data[name][0]
            suffix = "" if width==1 else f"[{width-1}:0]"
            lines.extend([{"bin":"@28","hex":"@22","dec":"@24"}[fmt],f"{name if name.startswith(top + '.') else top + '.' + name}{suffix}"])
        (out/(stem+".gtkw")).write_text("\n".join(lines)+"\n",encoding="ascii")
        pages.append((stem,title,note,rel))
        print(stem, *[f"{t/1000:.3f}ns" for t,_ in marks])

    view("01_cdc","01   配置写入与电机域接收",
         "检查锁存与接收相隔一个电机周期。首次 valid 前本地数据允许为 X，锁存后应为 3750。",
         [("b","总线时钟"),("m","电机时钟"),("bus_k","总线冻结 K","dec"),("cfg_req","发出请求"),
          ("cfg_meta","第一级同步"),("cfg_sync","第二级同步"),("local_k","接收寄存器 K","dec"),
          ("cfg_valid","本地数据有效"),("cfg_take","下个上升沿接受"),
          ("active_k","PWM 生效值","dec"),("cfg_ack","电机域应答")],
         [("bus_k",3750,"冻结配置"),("cfg_req",1,"发请求"),("cfg_valid",1,"锁存数据"),
          ("cfg_take",0,"Core 接收"),("applied",1,"更新 PWM"),("cfg_ack",1,"应答")],25,25)

    view("02_break","02   停钟期间的快速关断与故障通知",
         "看 gates 先归零，再看电机时钟恢复。同步运行状态可以短暂为 1，输出必须一直关闭。",
         [("m","电机时钟"),("brake","短脉冲 Break"),("gates","六路输出"),("fast_arm","快速输出许可"),
          ("capture","异步捕获"),("break_meta","第一级同步"),("break_sync","本地故障输入"),
          ("running","运行状态"),("fault","故障锁存"),("pending","中断挂起"),
          ("irq_motor","电机域 IRQ"),("b","总线时钟"),("irq","总线域 IRQ")],
         [("brake",1,"立即关断"),("break_meta",1,"第 1 拍"),("break_sync",1,"第 2 拍"),
          ("fault",1,"第 3 拍"),("pending",1,"第 4 拍"),("irq",1,"总线收到")],38,34)

    view("03_reset","03   电机侧复位与链路重连",
         "电机时钟暂停时先观察总线侧释放。电机恢复后第 2 拍邮箱和 Core 同时退出复位，链路稍后重连。",
         [("mrst","电机复位输入，低有效"),("gates","六路输出"),("b","总线时钟"),
          ("rst_bus_n","总线链路复位"),("men","电机时钟运行"),("m","电机时钟"),
          ("release_meta","电机释放第一级"),("rst_motor_n","电机链路复位"),("rst_core_n","Core 复位"),
          ("link_up","总线确认链路"),("running","运行状态")],
         [("mrst",0,"立即复位"),("mrst",1,"输入撤销"),("rst_bus_n",1,"总线释放"),
          ("release_meta",1,"电机第 1 拍"),("rst_motor_n",1,"电机第 2 拍"),("link_up",1,"重连")],39,55)

    view("04_snapshot","04   快照、清中断与清故障",
         "比较故障锁存、实时挂起和快照。清 IRQ 后故障仍在。清故障后，没有新 START 就不能恢复输出。",
         [("gates","六路输出"),("fault","实时故障"),("pending","实时挂起"),("irq","总线域 IRQ"),
          ("snap_take","快照请求被接受"),("snap_pending","快照中的挂起位"),("snap_done","快照返回完成"),
          ("clear_irq","清中断命令"),("clear_fault","清故障命令"),("running","运行状态")],
         [("fault",1,"记录故障"),("snap_pending",1,"返回快照数据"),("pending",0,"清挂起"),
          ("irq",0,"IRQ 撤销"),("fault",0,"清故障")],260,500)
    if cpu:
        view("05_cpu_irq","05   E203 固件处理最后一次 PLIC 40 中断",
             "第 8 次中断来自 GPIO 模拟的 Break。CPU 认领后清外设挂起位，IRQ 撤销后写回完成，故障继续保留。",
             [("gpio_break","GPIO 触发 Break"),("gates","六路输出"),("fault_break","Break 故障"),
              ("pending_break","Break 挂起"),("irq_cpu","总线域 IRQ"),("traps","进入中断次数","dec"),
              ("claims","认领 40 次数","dec"),("clears","清 IRQ 命令数","dec"),
              ("completes","完成 40 次数","dec")],
             [("gpio_break",1,"关断"),("traps",8,"进入中断"),("claims",8,"认领 40"),
              ("irq_cpu",0,"IRQ 撤销"),("completes",8,"完成 40")],1800,1600,True)

    core = "tb_cmd_format.dut.u_core."
    pwm = core + "u_pwm."
    view("06_irq_set","06   周期事件和清中断同拍",
         "观察 pending 最低位。清除请求和新事件同拍时，挂起值从 0042 变为 0043。电机域先置位 IRQ，总线域随后收到。",
         [("m","电机时钟"),(core+"period_evt","周期事件"),
          (core+"clear_irq","清除掩码","hex"),(core+"pending_q","挂起位","hex"),
          (core+"irq_motor_o","电机域 IRQ"),("b","总线时钟"),("irq","总线域 IRQ")],
         [(core+"period_evt",1,"事件与清除"),(core+"irq_motor_o",1,"保留事件"),
          ("irq",1,"总线收到")],38,35,cmd=True)
    view("07_fault_frame","07   软件故障与 PWM 帧末装载相遇",
         "帧末采到软件故障，取消待装载配置。高低侧请求全部归零，故障位 2 置位。配置结果为 4，K 保持 5000。",
         [("m","电机时钟"),(pwm+"frame_end","帧末条件"),
          (core+"sw_fault","软件故障"),(core+"cfg_pending_q","等待装载"),
          (core+"cancel_cfg","撤销配置"),(core+"pwm_applied","已装载"),
          (pwm+"rate_q","生效 K","dec"),(core+"cfg_result_o","配置结果","dec"),
          (core+"fault_q","故障位","hex"),("hi","高侧请求"),("lo","低侧请求")],
         [(core+"sw_fault",1,"帧末与故障"),(core+"cfg_result_o",4,"撤销完成")],
         42,52,cmd=True)
    if cpu:
        view("08_reset20","08   20 MHz 对照实验中的整机复位释放",
             "顶层复位在系统下降沿撤销，5 ns 后遇到电机上升沿。全部复位条件随后才放行，电机域再用两拍退出复位。理想仿真不包含布线延迟。",
             [("rst_sysclk","系统时钟 20 MHz"),("rst_mclk","电机时钟 100 MHz"),
              ("rst_top_n","顶层 reset_count[11]"),("first_motor_after_top","随后首个电机沿标记"),
              ("rst_join_n","全部复位条件放行"),("rst_meta_n","电机释放第一级"),
              ("rst_motor_n","电机复位输出")],
             [("rst_top_n",1,"顶层释放"),("first_motor_after_top",1,"相隔 5 ns"),
              ("rst_join_n",1,"条件齐备"),("rst_meta_n",1,"第 1 拍"),("rst_motor_n",1,"第 2 拍")],
             38,40,True)

    view("09_hall_pipeline","09   四次采样确认与预计算",
         "第一次 101 仅持续三次采样。第二次连续四次才更新相位，旧版和新版的确认条件重合，序号只加一。",
         [("m","电机时钟"),("hall","Hall 输入"),("sync_word","同步后的输入"),
          ("candidate","已保存的候选值"),("streak","连续次数","dec"),
          ("different","预存相位差异"),("candidate_ok","预存编码合法性"),
          ("match","末次采样相同"),("old_publish","Timing3 确认条件"),
          ("publish","J 版确认条件"),("code","已确认相位"),("number","相位序号","dec")],
         [("sync_word",5,"短脉冲"),("sync_word",1,"末次不符"),("different",1,"预存差异"),
          ("publish",1,"条件满足"),("number",2,"更新一次")],34,44,hall="hall_pipeline")
    view("10_hall_edge","10   Hall 更新与旧换相命令同拍",
         "SET_PHASE 携带原相位 001。确认 101 的同一沿返回 8，三相取消，六路请求归零。测试台曾暂停电机时钟以对准命令。",
         [("m","电机时钟"),("synced","已同步 Hall"),("update","确认条件"),
          ("cmd_take","命令握手"),("cancel","三相取消"),("confirmed","已确认相位"),
          ("seq","相位序号","dec"),("cmd_result","命令结果","dec"),
          ("phase_valid","驱动相位有效"),("gates","六路请求"),("evt","Hall 事件")],
         [("synced",5,"新采样"),("update",1,"命令与确认"),("cmd_result",8,"拒绝旧命令")],
         32,46,hall="hall_edge")
    view("11_hall_frame","11   非法 Hall 与 PWM 帧末同拍",
         "非法码 000 连续四次通过滤波。帧末撤销配置并锁存 Hall 故障，K 保持 5000，六路请求同步归零。下一拍中断挂起。",
         [("m","电机时钟"),("sync_word","已同步 Hall"),("publish","确认条件"),
          ("ok","本拍判定的合法性"),("frame_end","PWM 帧末条件"),("cancel_cfg","撤销配置"),
          ("applied","装载成功"),("rate","生效 K","dec"),("result","配置结果","dec"),
          ("hall_error","Hall 故障"),("gates","六路请求"),("pending","中断挂起","hex")],
         [("hall",0,"非法码输入"),("sync_word",0,"同步完成"),("cancel_cfg",1,"帧末与撤销"),
          ("hall_error",1,"锁存故障"),("pending",11,"中断挂起")],24,35,hall="hall_frame")

    if cpu:
        view("12_uart_rx","12   UART0 中断唤醒 E203 并读取首字节",
             "电脑发出小写 r。接收 FIFO 非空后 UART0 请求中断，CPU 从 PLIC 认领 3 号中断，读走 0x72，再写回 3 完成处理。",
             [("rx","串口 RX"),("rx_valid","FIFO 非空"),("uart_irq","UART0 中断"),
              ("uart_claims","认领次数","dec"),("rx_pop","CPU 读取 FIFO"),("consumed_byte","读到的字节","hex"),
              ("uart_completes","完成次数","dec"),("gpio_break","BREAK"),("gates","六路请求")],
             [("rx_valid",1,"字节就绪"),("uart_claims",1,"认领 3"),("uart_pops",1,"读出 72h"),
              ("uart_completes",1,"完成 3")],1500,1400,soc=True)

    nav = "".join(f'<a href="#{key}">{escape(title)}</a>' for key,title,_,_ in pages)
    cards = "".join(f'<section id="{key}"><a href="{key}.svg"><img src="{key}.svg" alt="{escape(title)}"></a>'
                    f'<p>{escape(note)}</p><small>GTKWave　<code>gtkwave.exe {file} {key}.gtkw</code></small></section>'
                    for key,title,note,file in pages)
    html = """<!doctype html><html lang="zh-CN"><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1"><title>BLDC J 版与 UART 时序仿真</title>
    <style>body{margin:32px auto;max-width:1250px;padding:0 3%;font:16px/1.6 "Microsoft YaHei",sans-serif;background:#f1f5f8;color:#173452}
    h1{margin-bottom:6px}nav{display:flex;flex-wrap:wrap;gap:6px 18px}a{color:#136365}
    section{margin:32px 0;background:white;padding-bottom:18px;border-radius:8px;overflow:hidden}
    img{width:100%;display:block}section p,small{margin:10px 2.5%}code{overflow-wrap:anywhere}</style>
    <h1>BLDC J 版与 UART 时序仿真</h1><p>20 MHz 总线与 100 MHz 电机时钟。点击波形可查看原图。图 05、08 和 12 为整机仿真，图 09 逐拍对照两个版本的 Hall，其余使用 ICB 测试主机。自检固件按 20 MHz 编译，测试台按 115200 波特双向收发 UART 命令并检查发送位宽，时间以各自 VCD 为准。数字仿真无法测出器件亚稳态或板级关断时间。</p>"""
    (out/"index.html").write_text(html+"<nav>"+nav+"</nav>"+cards+"</html>",encoding="utf8")
