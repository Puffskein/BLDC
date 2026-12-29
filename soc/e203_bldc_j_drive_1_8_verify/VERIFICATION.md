# J-DRIVE-1.8-VERIFY 仿真记录

所有结果均在主机离线生成。未连接硬件、未运行 Gowin、未生成 .fs。验证使用随包 14,076 字节固件与当前 RTL。外部时钟、Hall 和 ADC 由测试台提供。测量结果与仿真分开保存，`verification/hall_cw.txt` 是以往提供的手转记录。

| 检查 | 结果与原始记录 |
| --- | --- |
| 源文件、板型、引脚、换相表、ITCM | [检查通过](verification/board.log)，160 个 RTL，19 个引脚，六个相位组合。板端状态仍需验证 |
| Icarus 引脚和保护 | [512 种组合、六扇区、正逻辑、死区和急停](verification/adc.log)。定向测试包括停钟、复位和失效 Hall。单独的同步整流压力测试双向最短死区均为 1000 ns，实际固件关闭同步整流 |
| 主保护和控制器失联 | [ICB 9 组场景](verification/guard_live.log) 覆盖校零、新帧、峰值、DRYRUN 隔离、配置约束、停钟、异常帧、切断、超时及禁止自动重启。看门狗监视 500,000 个 sys20 周期内的控制器区间读取 |
| 采样与控制 | [时钟相位扫描](verification/sync_edges.log) · [正常控制周期](verification/sync_control.log) · [波形复核](verification/sync_audit.log) · [限流回放](verification/limit_replay.log) |
| E203 固件及引脚 | 14 项默认场景、1 项加长场景、1 项负向对照通过。[引脚波形复核](verification/drive_audit.log) · [串口与内测](verification/uart.log) · [故意破坏数字自测后检出错误](verification/negative/uart.log) |
| SoC 正常运行 | [六扇区与 STOP](verification/uart_drive-stop.log) · [800 RUN、1200 指令和 RPM 0](verification/uart_drive-run.log)。长测的 Hall 是预定轨迹，仅验证固件状态与响应 |
| SoC 异常 | [过流跳闸](verification/uart_drive-trip.log) · [持续限流](verification/uart_drive-limit.log) · [停转](verification/uart_drive-stall.log) · [急停](verification/uart_drive-s2.log) · [非法 Hall](verification/uart_drive-hall.log) · [复位](verification/uart_drive-reset.log) · [停钟](verification/uart_drive-watchdog.log) |
| 主机 C 模型 | [结果](verification/model.log) · [调速图](verification/model_online.svg)。覆盖 800→1200→600、PI 连续性、超时、故障、正反向边沿、标称电流换算 |

SoC 过流例从模拟输入变化到跳闸为 14.860 μs，适用于该相位。ICB 例从采样保持到跳闸为 13.550 μs。采样之间的短峰可能漏检。没有测量真实功率级、最大相电流或外部 MOSFET 的死区。

Verilator 全系统生成日志有原 E203 JTAG 模块的 3 处 CASEINCOMPLETE，详见 [日志](verification/verilator.log)。另对 bldc_icb 单独 lint 时有 5 条既有位宽告警。SoC 脚本屏蔽了宽度告警并使用理想时钟。本轮通过的是功能仿真，最终时序、CDC 约束命中和引脚实装仍由高云报告与台架确认。

## 复核随包记录

在工程根目录用 Python 3 运行，不需要 Gowin 或实板。

```bash
python3 -B tools/check_cw.py
python3 -B tools/check_sync_waves.py
python3 -B tools/check_drive_waves.py
```

## 重新仿真

本轮使用 Icarus、Verilator 5、C++20、主机 C 编译器及 Python。重跑会写 sim/build，随包 verification 不会改变。使用配置好环境的终端，VERILATOR_ROOT 指向含 include 的 Verilator 根目录。Windows 除 Icarus 和 Verilator 外还需 MSVC 的 C++ 工具。编译固件另需 RISC-V 裸机交叉编译器。

```bash
python3 -B tools/run_adc.py
python3 -B tools/run_boundaries.py
python3 -B tools/run_guard_live.py
python3 -B tools/run_selftest.py
python3 -B tools/run_limit_replay.py
python3 -B tools/run_sync_edges.py
python3 -B tools/run_sync_start.py
python3 -B tools/run_sync_start.py --nominal
python3 -B tools/check_sync_waves.py sim/build/sync_start
python3 -B tools/run_model.py
python3 -B tools/plot_session.py
python3 -B tools/run_uart.py
python3 -B tools/run_uart.py --only drive-run
python3 -B tools/run_uart.py --bad-vector
python3 -B tools/check_drive_waves.py sim/build/uart
```
