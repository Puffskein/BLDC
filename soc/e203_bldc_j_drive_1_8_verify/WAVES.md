# 用 GTKWave 看六路输出和保护

解压整包后从包根目录执行。每个预设和同名 VCD 放在一起，双击时若找不到数据，用以下命令显式指定两个文件。按 Home 或 Zoom Full 查看全图，再缩放到表中时间。

```bash
cd verification
gtkwave soc_drive_stop.vcd soc_drive_stop.gtkw
gtkwave soc_drive_trip.vcd soc_drive_trip.gtkw
gtkwave soc_drive_run.vcd soc_drive_run.gtkw
gtkwave model_online.vcd model_online.gtkw
```

## 先看实机版 SoC 的引脚

`soc_drive_*` 用 Verilator 运行 E203、随包 ITCM 固件、IP、顶层与板级适配器。`hin_pad`、`lin_pad` 才是仿真的外部输出，展开后位 0、1、2 分别为 U、V、W。`hi_on`、`lo_on` 是内部请求。`pad_oe` 是输出许可，撤销后两组均为 000。`locked_bus` 是总线侧读回，允许同步延迟。

| 预设 | 观察位置和判据 |
| --- | --- |
| `soc_drive_stop` | 44.507515 ms 许可，首载波留空。放大 44.608525 ms，首高侧脉冲 600 ns，下一次上升沿相距 100 μs。70 至 121 ms 看换相，三相上下管均有活动，同相不能同时为 1。136.208025 ms 后许可撤销，随后 DRYRUN 内部有活动，引脚仍为 000 |
| `soc_drive_trip` | 54.51、64.52、74.53、84.54 ms 附近看 `ack` 上升沿对应 `peak / level / ccr_u`。依次为 39/0/120、40/1/130、60/2/130、0/0/100。CCR 是本拍已应用值，后续变为 110。85.522375 ms 看 `adc_trip` 上升、`pad_oe` 清零、六路关闭，随后不会自动重启 |
| `soc_drive_s2`、`soc_drive_reset`、`soc_drive_hall` | 45.509 ms 附近放大至 ns。按键和复位事件在同一仿真时间戳封锁，非法 Hall=111 经同步滤波后封锁。测试程序观察点按 5 ns 递进。不可用这些仿真数字代替板上关断时间 |
| `soc_drive_watchdog` | 45.410 ms 暂停 sys20，约 31.25 μs 后 motor100 关断，随后 sys20 恢复并锁存主跳闸 |
| `soc_drive_limit`、`soc_drive_stall` | 144.614 ms 和 294.754 ms 附近观察撤销许可。前者连续 10 拍 HOLD，后者 Hall 停在合法状态。两例由控制器停机，ADC 硬件 TRIP 保持 0 |
| `soc_drive_run` | 约 3.22 s 对照 [UART](verification/uart_drive-run.log)，800 rpm 已进入 RUN。3.231 s 附近接收 RPM 1200，CCR 从 166 逐步升到 181，随后 RPM 0 停机。此处 Hall 由测试台预设，不随占空比变化 |

以上窗口从各自仿真开始计时。`CCR=120` 的占空比请求为 1.6%，高侧开通还要等待死区，不能直接按 1.6 μs 判断脉宽。

## 其他波形

- `guard_live` 用真实 ICB 事务和串行 ADC 模型。`scenario=8` 验证错误配置和重入被拒绝，`scenario=9` 模拟固件停止读 ADC_LIMIT，持续收帧仍在 25 ms 触发关断。
- `adc_trip` 是板级定向测试。观察 `hp/lp`、`brk` 和 `mclk`，包含电机时钟冻结期间的关断。`sync_control` 采用 391 RTC tick 的控制周期，`sync_start` 压缩了控制间隔。对照 `hold_marker`、`frame`、`peak`、`trip`，不要把注入开始、采样保持与输出关断视作同一时刻。
- `soc_guard` 是 DRYRUN，`soc_selftest` 是私有自测。`negative/` 是故意修改临时自测输入的失败检测。`ads7866`、`adc_guard` 和 `selftest` 可单独定位采样、锁存和私有测试。
- `model_online` 对应 [23 秒模型图](verification/model_online.svg) 和 [CSV](verification/model_online.csv)。180.173 ms 进入 PI，切换前后 CCR=290，下一拍 293。关注 target、reference、hall_rpm、ccr、i_ccr，7.007 s 与 13.012 s 左右发生改速。这里的 CCR 和机械转速来自独立 C 模型，不能据此预测这台电机。
