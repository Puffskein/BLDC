# BLDC125 · Timing4　20 MHz 系统与 Hall 预计算

**适用范围为 RTL 仿真和 Gowin 时序对照。** 请勿下载到开发板。本版使用 20 MHz 自检固件。顶层仍为片内 GPIO 回环，仅引出时钟、复位和串口。实板串口、调速命令及功率驱动接口尚未验收。

## 仓库目录与运行入口

在仓库根目录执行 `cd soc/e203_bldc_core125`，下面所有命令均相对于本目录。Windows 下可用 `python` 代替 `python3`。软件接口见[寄存器表](doc/registers.md)和[电机域接口](doc/core.md)。

- `rtl/`、`gowin_prj/` 和 `firmware/` 包含本次验证的设计输入，含 156 个设计源、头文件、PLL、CST、SDC 和经校验的 ITCM 镜像。工程使用 `gowin_prj/primer25k.sdc`。不要再叠加可选的 `constraints/` 端点模板。
- `sim/`、`boundary/`、`diagnostics/` 为仿真输入。Ubuntu 可用 `bash build_ubuntu.sh soc` 运行 46+16 组并校验，再用 `python3 -B boundary/run.py .` 独立检查边界。可另用 `python3 -B diagnostics/run_mailbox.py` 观测一次 CPU 自检的 CFG、CMD 和 SNAP 传输。
- 复测写入 `verification/timing/` 和 `boundary/run_*/`。仓库已跟踪的早期 `verification/` 记录、`doc/inputs.json`、`diagnostics/compare.py` 对应旧基线 `d01fe7a`。在旧提交中复核该组历史记录。当前 [SHA256SUMS](SHA256SUMS) 校验本目录源码及配套输入，不把既有归档当成本轮结果。
- `run_gowin.py --check` 校验工程文件清单和输入的哈希。实际布局布线需要本机安装 Gowin，使用下方命令或 GUI 运行。

## 20 MHz 自检固件

[板级配置](firmware/base/src/bsp/hbird-e200/env/board.h) 与 CLKOUT0 一致。CPU、ICB 和 UART 使用 20 MHz。RTC 按 512 分频，每拍 25.6 µs，实际为 39062.5 Hz。BSP 的 `RTC_FREQ` 整数接口返回 39062 Hz。Hall 测速使用独立的 100 MHz 电机时钟，换算不受本次修改影响。

UART 目标为 115200 8N1。每位的时钟数取最近整数 174，写入 DIV=173。发送位宽为 8700 ns，实际约 114942.53 波特，偏差约 −0.22%。[整机测试](sim/tb_soc_bldc.sv) 按主机标称速率解码 `BLDC_OK`，另测首字节的位宽，并从 RX 引脚送入 0xA5 检查接收 FIFO。固件尚未解析串口命令。日志见 `verification/timing/soc/tb_soc_bldc.log`。

随包提供重编的 ITCM 镜像。修改固件时使用带 Newlib Nano 的 RISC-V GCC，在本目录运行 `python3 -B tools/build_firmware.py`，再执行下方整机回归。发布镜像使用 xPack 13.3.0-2，ELF 已移除调试信息。更换 `ram.hex` 后需重新综合、布局布线并核查时序。重新编译后，文件摘要可能与发布清单不同。

## 在高云打开

打开本目录的 [gowin_prj/e203_bldc_soc.gprj](gowin_prj/e203_bldc_soc.gprj)。工程使用相对路径，保持目录结构。请勿把 sim 目录或旧工程中的文件加入综合。

| 设置 | 核对值 |
|---|---|
| Device / Top | GW5A-LV25MG121NC1/I0 · e203_primer25k_top |
| Verilog Language / Include Path | SystemVerilog 2017 · 本工程 rtl/core |
| Use CPU as GPIO / Run Timing Driven | 均开启 |
| Place / Route | 与 Timing3 保持相同版本和选项，Tcl 脚本显式指定 1/1。沿用相同 Hold 修复设置 |
| SDC / CST | [primer25k.sdc](gowin_prj/primer25k.sdc) 与 [primer25k.cst](gowin_prj/primer25k.cst) 各加载一次 |
| 时钟 | clk50 20 ns，sys20 50 ns，motor100 10 ns，rtc39k 25600 ns |

从综合重新运行到布局布线。GUI 结果见 `gowin_prj/impl/pnr/`。表格中的选项需在 GUI 核实。也可以在本目录用以下脚本代替 GUI 构建，第一条仅检查项目。

```bash
python3 -B run_gowin.py --check
python3 -B run_gowin.py
```

若找不到 gw_sh，可在第二条命令末尾追加 `--gw-sh /安装目录/IDE/bin/gw_sh`。脚本使用临时副本构建，输出放在 `verification/timing/fpga/`。请保留控制台日志、`impl/pnr/e203_bldc_soc_tr_content.html` 和实际选项。

## 相比 Timing3 改动的两份综合 RTL

基线为 BLDC125_Timing3_20MHz_STA。PLLA、SDC、CST、PWM、死区、测速、IRQ、跨域邮箱、BREAK、RESET 均保持原版。没有新增时序例外。两处代码改动如下。

1. [bldc_hall.sv](rtl/bldc/bldc_hall.sv) 在保存候选值时预存两位。候选编码是否合法存入 `candidate_valid_q`，相对已发布相位是否变化存入 `candidate_changed_q`。滤波长度 N≥2 时，仍在最后一拍检查采样匹配及次数是否足够。N=0 或 1 时直接使用当前的同步样本。确认后消费变化标志，复位和重配清空预存结果。两级输入同步器保持原样。
2. [bldc_core.sv](rtl/bldc/bldc_core.sv) 改为使用 Hall 新增的组合输出 `valid_after_edge_o`。稳定同码时，合法性掩码没有改变，查表的值必然与已发布值相同。因此可按采样是否通过滤波直接选择合法性，无须等相位变化判断结束再送到故障与 PWM 配置仲裁。未确认或重配当拍保持原有判断。原 `candidate_valid_o` 保留实时查表语义。

```text
同步样本 ──┬── 保存候选值、合法性、相位差异 ──┐
           └── 最后一次采样匹配和滤波计数 ────┤
                                               ├─ 相位更新、拒绝过期命令、三相取消
                                               └─ 本拍合法性、故障、配置装载仲裁
```

确认沿记为 E。合法跳变与旧 SET_PHASE 同时到达时，E 拒绝旧命令并清空驱动请求。非法编码在运行中确认时，E 锁存故障并撤销待装载配置。正常事件仍在 E+1 进入测速与中断逻辑。同拍快照遵循原来的整体延迟，E 及 E+1 读取前一组完整状态，E+2 能读到包含新事件的状态。

## 复现测试和波形

使用 Python 3.10 以上、Icarus Verilog 与 vvp，在本目录运行。

```bash
python3 -B sim/run_timing.py --soc
python3 -B tools/check_results.py
```

打开本地生成的 `verification/timing/index.html`。每张图有对应的 SVG、VCD 和 GTKWave 预设。时钟配置由 tb_clock 和整机测试分别检查。串口波形位于 soc/cpu_irq.vcd，可查看 tx、rx、rx_valid 和 rx_byte。

| 测试 | 验证内容 |
|---|---|
| [tb_hall_pipeline.sv](sim/tb_hall_pipeline.sv) | 与 [Timing3 参考模块](sim/bldc_hall_timing3.sv) 在两种配置模式下逐拍对照全部原输出和旧版 Core 的本拍合法性判断。参考文件只改模块名，脚本核验原文件哈希。覆盖末次不符、重配、首次同码确认、复位、全部 256 种编码掩码、65535 拍滤波、序号回绕 |
| [tb_hall_edge.sv](sim/tb_hall_edge.sv) | 旧命令、非法编码、中断清除与新事件冲突、死区到期、BREAK 短脉冲和三个快照时刻。为对准命令，部分用例暂停测试台的电机时钟 |
| [tb_hall_frame.sv](sim/tb_hall_frame.sv) | 电机时钟连续运行。测试合法跳变、非法跳变和第 4 次采样不符与 PWM 帧末装载重合，并测试 N=1 旁路 |

原有 31 组定向仿真与 16 组回归继续运行。新增 1 组双版本对照和两类各 7 组接口测试，合计 46 组定向、16 组回归。接口相位为 0、1700、2777、2778、2779、1 和 9999 ps，后两组在 20 MHz 与 100 MHz 同沿前后各偏移 1 ps。数字仿真无法测出器件亚稳态或布线延迟。

### 三张新增图怎么读

| 图 | 零偏移测试的观察点 |
|---|---|
| 09 四次采样 | 101 第一次仅维持三个样本，序号不变。第二次到 285 ns 时才发布。Timing3 和 Timing4 的确认条件重合，序号从 1 变为 2 |
| 10 同拍旧命令 | 9135 ns 确认 001 → 101，命令结果为 8，三相取消，驱动请求从 001010 变为 000000 |
| 11 帧末故障 | 107765 ns 确认非法 000，故障锁存，配置结果为 4，生效 K 保持 5000。107775 ns 查看中断挂起。对照用例中合法变化允许 K 更新为 3750 |

## 单独复测原版边界

在本目录运行 `python3 -B boundary/run.py .`。这套独立的 [测试台](boundary/tb_hall_boundary.sv) 保留 Timing3 的激励和判据，结果在新建的 `boundary/run_*/`。检查 result.json 中 status 为 PASS、passed 为 20。与上面的 62 组测试分开统计。

只切换 Hall 第 1 位，从 010 变为 000。以 F 表示帧末上升沿。F−1 或 F 确认时必须撤销，K 保持 5000，APPLIED 为 1。若晚到 F+1，则先装载 K=3750，APPLIED 为 2，随后关断。另覆盖 V 相低侧有效期间停钟复位、两拍释放且不自动重启。此处 F±1 表示相邻电机时钟沿。

## 时序验收

| 对照记录 | sys20 Fmax | motor100 Fmax | motor100 Setup 违例端点 | 最差 Setup |
|---|---:|---:|---:|---:|
| Hall 优化前的 20 MHz 报告 | 20.159 MHz | 98.334 MHz | 4 | −0.169 ns |
| 更新固件前的 20 MHz 布线截图 | 21.711 MHz | 100.452 MHz | 0 | +0.045 ns |

后一张截图中四个时钟的 Setup 和 Hold 端点违例数均为 0。没有同轮完整报告与虚拟机输入清单，尚无法将截图与这份仓库源码逐文件对应。重新实现后需复查下列项目。

1. 核实 sys20、motor100 频率及 Setup、Hold、Recovery、Removal、最小脉宽的余量。检查未约束路径、TA1117 和 25 组延迟预算的实际命中情况。
2. 复查 Hall 同步输出和候选寄存器至 PWM 计数逻辑的路径，包含 N=0/1 旁路。检查 V 相死区驱动数据端、RESET 的 CLEAR 和 BREAK 的 PRESET。
3. [报告分类脚本](tools/timing2.py) 只汇总抽样路径。请保留本次实现的日志、时序报告和布局布线参数。
