# E203 与 Hall 仿真实验

在本地仓库打开 [九个波形视图](../../../verification/main_hall/waves/index.html)，点 **04 Hall 通知与中断清除**。这是把 CPU、ICB、Hall 串起来的一个例子。接着用 02 看 CPU 怎样写，03 看 CPU 读到了什么，最后用 07～09 单独改变 Hall 输入。时间标记来自 [默认运行记录](../../../verification/main_hall/waves/summary.txt)，再次运行时以新目录中的时间为准。

## 1　怎样得到自己的波形

- **直接看已有波形**　下载或克隆完整仓库，双击 `verification/main_hall/waves/index.html`，离线可用。GitHub 文件页显示 HTML 源码，交互操作需在本地浏览器中进行。顶栏切换视图，下方按钮定位事件，单击波形定位红线，左侧显示游标处的值。点「放大」能看到单拍脉冲，点「定位用例」恢复。本目录的 `viewer.html` 是生成波形页使用的模板。
- **重新跑完四组测试**　双击 `run_all.cmd`。只看 Hall 时双击 `run_hall.cmd`。通过后会打开本次的波形页。输出保存在 `runs/日期_时间/`，以前的结果会保留。出现 `ALL REQUESTED CHECKS PASS` 才表示本次选中的测试和预设都完成。核对 `summary.txt` 里的 `Cases`。
- **在 GTKWave 中看**　打开结果目录，双击 `04_hall_irq.cmd`、`03_read.cmd` 或 `08_speed.cmd` 等。每个脚本会同时加载原始 VCD 和对应的 .gtkw 信号列表、数制与时间窗口。用鼠标左键点波形放置游标，对照左侧数值。单独打开 VCD 时需要自己选信号。CPU 复位和 PLL 等待较长，若看到一大片空白，用下文给出的时间定位。窗口位置还会受到 GTKWave 版本和显示大小影响。

也可以在 `sim/main_hall/wave_lab/` 目录打开 PowerShell，每次选择一行命令运行。Linux 可将 `python` 改成 `python3`。在无图形界面的环境下省略 `--browse`，稍后打开输出目录的 `index.html`。

```powershell
python -B -X utf8 run.py --browse
python -B -X utf8 run.py --case config --browse
python -B -X utf8 run.py --case cpu --browse
python -B -X utf8 run.py --case events --browse
python -B -X utf8 run.py --case hall --gap 150 --filter 6 --browse
```

需要 Python 3.10 或更新版本、Icarus Verilog 的 `iverilog` 和 `vvp`。GTKWave 可选。Windows 启动脚本优先从 PATH 寻找工具，找不到 `iverilog.exe` 时还会检查 `C:\iverilog\bin`。若双击脚本时找不到工具，请在 PowerShell 中用 `Get-Command python,iverilog,vvp,gtkwave` 核对路径。已生成的网页无需安装仿真工具。

## 2　四组测试分别运行什么

| 测试 | 测试代码 | 运行程序与观察对象 | 波形 |
|---|---|---|---|
| config | [tb_cpu_config.sv](tb_cpu_config.sv) | E203 运行配置专项程序 [cpu_config.c](cpu_config.c)，先写 A、再写 B，最后故意提交越界值 | [01](../../../verification/main_hall/waves/index.html#01_config) · [config.log](../../../verification/main_hall/waves/config.log) |
| cpu | [原仿真顶层](../tb_e203_hall.sv) 和 [cpu_probe.sv](cpu_probe.sv) | E203 运行 [main.c](../../../firmware/main_hall/main.c)，外部 Hall 跳变，跟踪配置、快照、3 次中断和返回 | [02](../../../verification/main_hall/waves/index.html#02_icb) · [03](../../../verification/main_hall/waves/index.html#03_read) · [04](../../../verification/main_hall/waves/index.html#04_hall_irq) · [cpu.log](../../../verification/main_hall/waves/cpu.log) |
| events | [事件激励](../tb_e203_events.sv) 和 [events_probe.sv](events_probe.sv) | 用同一主程序检查周期事件、Break、清源、完成、返回与重复中断 | [05](../../../verification/main_hall/waves/index.html#05_irq) · [06](../../../verification/main_hall/waves/index.html#06_break) · [events.log](../../../verification/main_hall/waves/events.log) |
| hall | [tb_hall_lab.sv](tb_hall_lab.sv) | 直接实例化 [bldc_hall.sv](../../../rtl/bldc_hall.sv) 与 [bldc_speed.sv](../../../rtl/bldc_speed.sv)，逐拍比较期望值 | [07](../../../verification/main_hall/waves/index.html#07_filter) · [08](../../../verification/main_hall/waves/index.html#08_speed) · [09](../../../verification/main_hall/waves/index.html#09_recover) · [hall.log](../../../verification/main_hall/waves/hall.log) |

前三组使用 [prepare_soc.py](../../../tools/main_hall/prepare_soc.py) 生成的 25K 仿真副本，包含该脚本的 PLIC 适配、PLL 行为模型和完整锁定等待。输入 50 MHz，系统域约 18 MHz，电机域 100 MHz。由 E203 RTL 执行 ITCM 中的程序发起访存。探针仅观察内部信号并为波形添加事件标记。

## 3　CPU 写配置，先看 02，再看 01

从 [bldc_drv.c](../../../firmware/main_hall/bldc_drv.c) 的 `bldc_commit` 往下找。数据通过 [bldc_icb.sv](../../../rtl/bldc_icb.sv) 进入 [bldc_regs.sv](../../../rtl/bldc_regs.sv) 的影子寄存器，提交后由 [bldc_core.sv](../../../rtl/bldc_core.sv) 装载到电机域。寄存器偏移见 [bldc_drv.h](../../../firmware/main_hall/bldc_drv.h)。

**在 02 里认出一次正确的写。** 在 `clk_bus` 上升沿到来前，确认 `cmd_valid=1`、`cmd_ready=1`、`cmd_read=0`、`cmd_wmask=0xF`。同时读地址和数据。再确认应答握手时 `rsp_valid=1`、`rsp_ready=1`、`rsp_err=0`。最后还要检查电机域真的装载了配置。

| 默认时间（µs） | CPU 写地址 | 写入数据 | 含义 |
|---:|---|---|---|
| 2134.155962 | 0x10040010 | 0x270F0000 | ARR=9999，PSC=0 |
| 2136.433758 | 0x10040024 | 0x007E0004 | 合法码掩码 0x7E，连续 4 拍确认 |
| 2138.155994 | 0x10040028 | 1 | 提交这一组配置 |

查看 `cfg_busy`、`cfg_apply`，然后核对 `active_arr=9999`、`filter_ticks=4`、`applied_seq=1`。网页显示变化后的值。在握手沿后信号可能已经撤销，可以用 [icb.csv](../../../verification/main_hall/waves/icb.csv) 核对上升沿前 1 ps 的值。每笔 BLDC 访问分为 cmd 和 rsp 两行，写数据在 cmd 行，读数据在 rsp 行。CSV 只记录 cpu 组的 BLDC 从端口，PLIC 访问看 04。

**01 用另一份专用程序验证整组更新。** 点「写 B 影子」时，`shadow_arr` 已是 1999，`active_arr` 应仍为 999。点「B 生效」时，U/V/W 应同时由 100/300/500 变为 400/800/1200，滤波改为 6 拍。最后直接写 U=2001，超过 ARR+1=2000。总线写成功，硬件拒绝本次提交。应见 `cfg_result=1`，`accept_seq=done_seq=3`、`applied_seq=2`，活动 U 仍为 400。这里的拒绝属于预期通过条件。

## 4　一次中断和一次状态读取怎样对应

打开 **04**，定位第二次 Hall 中断。切到 **03** 可以放大同一份 `cpu.vcd` 中的读操作。表中时间单位为 µs。

| 时间 | 观察点 | 要看到的结果 |
|---:|---|---|
| 2184.212 | 外部输入与确认相位 | `hall_pin` 从 011 到 010，经过同步、滤波后 `hall=010`，`hall_seq=3` |
| 2184.265 起 | 事件到 CPU | `hall_evt` 脉冲，`pending=2`，`irq_motor → irq_bus → plic_ext_irq`，随后 `trap` 有效且 `cause=0x8000000B` |
| 2186.767 | PLIC 领取 | 从 0x0C200004 读出 `claim_id=40` |
| 2189.323 | CPU 发起快照 | 向 0x10040034 写 1，`snap_busy` 拉高。等待 `snap_done`、`snap_ok`，软件检查 FLAGS[2] 和 STATUS[5] |
| 2191.823～2192.990 | CPU 取回状态 | 03 中依次核对下表四笔读应答，`rsp_fire=1` 且 `rsp_read=1` |
| 2198.379～2200.156 | 发送清除命令 | 先向 ARG 写掩码 2，再向 CMD 写操作码 2。看 `clear_mask` 和电机域 `irq_clear`，随后 `pending`、`irq_bus` 回落 |
| 2203.934 | PLIC 完成 | 向 0x0C200004 写回 `complete_id=40` |
| 2205.601 | 返回原程序 | `mret` 后出现 `resume`。探针已核对返回后第一条提交指令的 PC 等于保存的 mepc，中断使能也已恢复 |

**在 03 点「读完四字」**，对照 [快照读取函数](../../../firmware/main_hall/bldc_drv.c) 和以下四个探针值。读地址是探针在命令握手时保存的标签，读数来自 ICB 返回。对同一个寄存器连续读到相同的值时，数据线可能没有跳变。

| 地址 | 波形探针 | 本次读数 | 含义 |
|---|---|---|---|
| 0x10040044 | read_snap0 | 0x001A0003 | 位 20、19 均为 1，编码合法且已有样本。位 18～16 是 010，低 16 位为序号 3 |
| 0x10040048 | read_snap1 | 0x00000002 | 位 1 为 Hall 更新 |
| 0x1004004C | read_ticks | 2228，即 0x8B4 | 两次确认跳变相隔 2228 × 10 ns = 22.28 µs |
| 0x10040050 | read_speed | 1 | 位 0 有效，位 1 未超时 |

`0x8000000B` 表示机器外部中断，`40` 是 PLIC 的 BLDC 中断号，`2` 是外设内的 Hall 事件掩码。三者各有用途。启动时程序还会读取、清除一次初始样本，所以共 4 次快照、16 个读回字、4 次清源，其中 3 次真正进入中断。中断服务函数见 [handle_m_ext_interrupt](../../../firmware/main_hall/main.c)。

**05 和 06 检查另两种来源。** 05 的第一次 `pending=1` 来自向空闲定时器输出注入的一拍事件，第二次 `pending=4` 来自 Break 输入，两次均应领取 40 并返回，无重复进入。领取时 PLIC 挂起位可先下降，外设挂起位等清源命令到达才下降，冻结的 `snapshot_pending` 可以继续保持原值。判断新中断要看 `trap`，因为 `mcause` 可能保留上一次的数值。06 放大了两次电机时钟沿之间的 3 ns 脉冲，清中断后 `break_latched` 应仍为 1，六路输出全为 0。

## 5　Hall 如何设参数、读相位和换算速度

在 07～09 的单元仿真里，`--filter` 取 2～16，表示连续相同的采样次数。`--gap` 取 32～240，表示输入两次跳变之间的基础拍数。慢速段自动使用两倍间隔。两项参数只改变 hall 组。02～04 使用主程序配置和另一套输入时序，所以会读到 2228 拍。

1. **07 毛刺过滤**　`hall_raw → hall_sync → hall_state`。默认滤波 4 拍，130～160 ns 的 111 毛刺只有 3 拍。同步值可以短暂变化，确认值保持 001，序号保持 1，不能新增 `hall_evt`。
2. **08 六步采集**　确认码应依次为 `001 → 011 → 010 → 110 → 100 → 101 → 001`。第一次稳定采样建立位置，六次变化对应序号从 1 走到 7。每次确认变化只出现一个时钟周期的事件。
3. **08 测速**　点「首个跳变」看 1.285 µs，此时只记录时间。再点「第二跳」看 2.285 µs，最后点「首次测速有效」看 2.295 µs。测速逻辑下一拍才使用事件，此时 `speed_valid=1`，`period_ticks=100`。5.295 µs 变为 200，8.295 µs 回到 100。改用 `--gap 150 --filter 6` 后应为 150 → 300 → 150。
4. **09 失效与恢复**　稳定 000 会被采样，但属于非法码。9.285 µs 出现 `hall_invalid`，下一拍旧速度失效。恢复后保持静止，17.415 µs 超时，`speed_timeout=1`、`speed_valid=0`、`period_ticks=0`。随后第二次有效跳变后的 19.485 µs 恢复有效。测试将超时缩短为 512 拍，即 5.12 µs。原模块默认 100000000 拍，在 100 MHz 下为 1 秒。

测速硬件给出的是相邻有效跳变的间隔。只有实际电机每电周期有 6 次相邻有效跳变、极对数 p 已知、`speed_valid=1` 且没有超时时，才可按 `RPM = 60 × 100000000 / (6 × p × period_ticks)` 换算。原程序中 `verified_pole_pairs` 默认 0，会跳过真实 RPM 换算。六步顺序是仿真激励，不能据此确定实际接线、方向和换相表。

## 6　定位失败

| 现象 | 先检查 |
|---|---|
| 写入成功，活动值未变化 | 02 的提交地址、`cfg_busy`、`cfg_apply`，再核对 01 的结果码和生效序号 |
| 快照数据不对 | 先查 03 的完成标志、有效位，再打开 icb.csv 按 rsp 行核对四个地址和值 |
| 外设有事件，CPU 未进入中断 | 04 依次查 `pending`、中断使能、两个时钟域的 IRQ、PLIC 和 CPU 的 MIE/MEIE |
| 领取后反复进入或未返回 | 查清除掩码、`irq_clear`、`complete_id`、`mret`、`resume`，并确认期间有无新事件 |
| Hall 有变化但速度无效 | 先查稳定拍数和合法码，再确认是否已有两次有效跳变，是否超时 |
| 脚本报告 firmware changed | 对照报错的固件，按下文重新编译。不要直接修改 seal.json |

运行入口 [run.py](run.py) 默认使用仓库 `firmware/main_hall/rom/` 下的两份 ITCM 镜像，先比对源文件和镜像的 SHA-256。源码注释变化也会触发检查。修改 C、汇编或链接脚本后，可在此目录用 `python -B -X utf8 run.py --zig zig --browse` 重新编译，需 Zig 0.13 在 PATH 上，或把第二个 zig 换成 zig.exe 的完整路径。新镜像只保存在本次结果中。修改测试协议或期望值时也要同步审阅自检条件与 [波形预设](waves.py)。

仿真使用数字输入，未连接开发板或真实电机。测试没有下发启动命令。周期事件注入只验证中断通路，尚未验证 PWM 定时器自行溢出、板级脉宽、真实转速或功率驱动。
