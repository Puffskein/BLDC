# 用 GTKWave 看六路输出和保护

解压整包后从包根目录执行。每个预设和同名 VCD 放在一起，双击时若找不到数据，用以下命令显式指定两个文件。按 Home 或 Zoom Full 查看全图，再缩放到表中时间。

```bash
cd verification
gtkwave soc_drive_crossover.vcd soc_drive_crossover.gtkw
gtkwave soc_drive_4130.vcd soc_drive_4130.gtkw
gtkwave soc_drive_tuned.vcd soc_drive_tuned.gtkw
gtkwave history_A.vcd history_A.gtkw
gtkwave history_B.vcd history_B.gtkw
gtkwave history.vcd history.gtkw
gtkwave capture.vcd capture.gtkw
gtkwave trip_trace.vcd trip_trace.gtkw
gtkwave soc_drive_limit.vcd soc_drive_limit.gtkw
gtkwave soc_drive_stop.vcd soc_drive_stop.gtkw
gtkwave soc_drive_trip.vcd soc_drive_trip.gtkw
gtkwave soc_drive_run.vcd soc_drive_run.gtkw
gtkwave model_online.vcd model_online.gtkw
```

## 对比起转阶段的限流

打开 `soc_drive_4130` 和 `soc_drive_tuned`，先把 `tune_hold`、`tune_reduce`、`peak`、`ack`、`level`、`startup_level`、`ccr_u`、`hall`、`pad_oe` 和 `adc_trip` 放到一起。按 ack 上升沿对齐控制拍，两个用例的串口准备时间相差约 2 ms。三相输入为仿真注入，Hall 固定为 101。

- 第 1 拍，二者 peak=461，等级均为 2，CCR 从 120 降至 90。后续 9 拍回升至 180。
- 第 11 至 20 拍，默认看 156.27 至 246.36 ms，调参看 158.26 至 248.36 ms。两者的固定 level 均为 1。默认 startup_level=1，CCR 停在 180。改值组 startup_level=0，已应用值从 180 升到 270，下一次请求为 280。
- 默认组因连续限流关断，调参组由测试台发 STOP，两组 adc_trip 均为 0。二者都没有进入闭环。对应的每拍请求见[对照表](TUNE.md)。看升速和 PI 请改用 soc_drive_run 和 model_online。

另看 soc_drive_crossover，按 ack 上升沿计数。第 5 拍 PK=167，接管时 CCR=160 不变。第 6 拍 PK 仍为 167，控制器已采用 level=1。第 7 拍 PK=240，控制器采用 level=2，CCR 降为 130。再看 adc_trip 和输出封锁。实际采用的等级与拍号见[接管日志](verification/start_crossover.csv)。

## 两个采样窗口

`history_A` 和 `history_B` 来自 [SoC 串口回包](verification/uart_drive-trip.log)。每窗 32 行，两窗均在 `record_index=23` 显示 `trigger=1`。使用 `sample_view=1` 的位置查看采样命令。A 的 `du=-599`，B 的 `du=-600`，两次均为 `slot=0`、`tick10ns=133`、`hall_cba=101`，V 高侧和 U 低侧命令有效。这是测试台人为安排的输入。实机数据按 [解码说明](TRACE.md) 生成同样的视图。

**上述两个视图的横轴是样本序号。** 每条占四个虚拟格，命令在两条之间置 X。不要用它们读死区或脉宽。两窗星号处的 ADC 序号不同，不能按相同横轴直接对齐。

`history` 是循环缓冲区的 RTL 定向测试，`capture` 是 ADC 时序和上下文采集测试。二者和下方 SoC 仿真可按仿真时标查看。对照 [九种相位结果](verification/capture.log) 和 [循环缓冲区结果](verification/history.log)。

## 先找第一次跳闸

`trip_trace` 用串行 ADC 模型和 ICB 事务。选 `scenario=1`，从 `trip` 上升沿往前看，`level` 在 363、599 码时都是 2，600 码才跳闸。记录通道延后一拍显示，关断无需等待记录。`first_u/v/w` 减 `zero_u/v/w` 得各相码差。随后 `peak` 增至 748，但 `best` 仍为 600，`trip_seq` 不再变化。再看 `bad_mask=4`、`post=1`，说明靠近量程边界的坏帧出现在跳闸后。该用例独立于下表的 SoC 用例。串口字段见[故障读回单](TRACE.md)。

## 实机版 SoC 的引脚

`soc_drive_*` 用 Verilator 运行 E203、随包 ITCM 固件、IP、顶层与板级适配器。`hin_pad`、`lin_pad` 才是仿真的外部输出，展开后位 0、1、2 分别为 U、V、W。`hi_on`、`lo_on` 是内部请求。`pad_oe` 是输出许可，撤销后两组均为 000。`locked_bus` 是总线侧读回，允许同步延迟。

| 预设 | 观察位置和判据 |
| --- | --- |
| `soc_drive_stop` | 放大 46.266425 ms，首高侧脉冲 600 ns，下一次上升沿相距 100 μs。之后看 Hall 完整换相，六路均有活动，同相不会同时为 1。停机后 DRYRUN 内部有活动，引脚仍为 000 |
| `soc_drive_trip` | 在 56.173、66.180、76.191、86.200 ms 附近看 ack 上升沿的 peak、level 和 ccr_u。依次为 159/0/120、160/1/130、240/2/130、0/0/100。随后 CCR 变为 110，再看 adc_trip 上升时 pad_oe 撤销、六路关闭。串口 STARTPEAK 的 T=5 对应未走完的区间 |
| `soc_drive_s2`、`soc_drive_reset`、`soc_drive_hall` | 47.166 ms 附近放大。比较 s2、reset 或 hall_pad=111 到 pad_oe 撤销的间隔。采样分辨率 5 ns。仿真时差不代表实物延时 |
| `soc_drive_watchdog` | 找 pause_sys20 上升沿和随后 motor_watchdog、pad_oe 的变化 |
| `soc_drive_limit`、`soc_drive_stall` | 前者首拍 471，随后 470，连续 10 拍降额，已应用 CCR 依次 120、90、60、30、0 并保持 0。后者 Hall 固定到无边沿超时。两者 adc_trip 均为 0 |
| `soc_drive_run` | 约 3.232 s 已进入 800 rpm 的 RUN。再看串口改为 1200，参考开始上升，随后 RPM 0 停机。Hall 由测试台预设。对照 [UART](verification/uart_drive-run.log) |

确切事件时间见[波形自动检查](verification/drive_audit.log)。

以上窗口从各自仿真开始计时。`CCR=120` 的占空比请求为 1.6%，高侧开通还要等待死区，不能直接按 1.6 μs 判断脉宽。

## 其他波形

- `guard_live` 用真实 ICB 事务和串行 ADC 模型。`scenario=8` 验证错误配置和重入被拒绝，`scenario=9` 模拟固件停止读 ADC_LIMIT，持续收帧仍在 25 ms 触发关断。
- `adc_trip` 是板级定向测试。观察 `hp/lp`、`brk` 和 `mclk`，包含电机时钟冻结期间的关断。`sync_control` 采用 391 RTC tick 的控制周期，`sync_start` 压缩了控制间隔。对照 `hold_marker`、`frame`、`peak`、`trip`，不要把注入开始、采样保持与输出关断视作同一时刻。
- `soc_guard` 是 DRYRUN，`soc_selftest` 是私有自测。`negative/` 是故意修改临时自测输入的失败检测。`ads7866`、`adc_guard` 和 `selftest` 可单独定位采样、锁存和私有测试。
- `model_online` 对应 [23 秒模型图](verification/model_online.svg) 和 [CSV](verification/model_online.csv)。180.173 ms 进入 PI，切换前后 CCR=290，下一拍 293。关注 target、reference、hall_rpm、ccr、i_ccr，7.007 s 与 13.012 s 左右发生改速。这里的 CCR 和机械转速来自独立 C 模型，不能据此预测这台电机。
