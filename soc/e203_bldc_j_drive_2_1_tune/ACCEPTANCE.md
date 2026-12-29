# J-DRIVE-2.1-TUNE 高云构建结果

[本次 SRAM 位流](verification/gowin/e203_bldc_drive_2_1_tune.fs)已完成布局布线和报告核查。**未下载开发板，未启动电机。** 这次可以直接核对位流，不需要为每次更改启动 L1 或 L2 重跑高云。

| 构建项 | 结果 |
| --- | --- |
| 工程 | Board19，GW5A-LV25MG121NC1/I0，顶层 e203_primer25k_top |
| 工具 | Gowin V1.9.9.03 Education，时序驱动，Place 1，Route 1 |
| 资源 | 逻辑 13,521 / 23,040，寄存器 6,958 / 23,280，CLS 9,861 / 11,520，PLL 1 |
| 位流 | 7,232,970 字节，SHA-256 为 `dbccf01ec48d37ae0f65bbbd895baab13b6264f8f45ac00ba159495c433a4184` |

归档目录为 [verification/gowin](verification/gowin/)。重新构建后，请检查新生成的 `board19/impl/pnr`，不要将归档报告复制到新工程中代替本次结果。

## 静态时序

分析了 37,799 条路径、21,923 个端点。四个时钟的 Setup 和 Hold 违例端点均为 0，TNS 均为 0。

| 时钟 | 目标 MHz | Fmax MHz |
| --- | ---: | ---: |
| clk50 | 50.000 | 209.891 |
| sys20 | 20.000 | 20.504 |
| motor100 | 100.000 | 102.531 |
| rtc39k | 0.039 | 1398.907 |

| 检查 | 所列最小裕量 ns | 最紧路径简写 |
| --- | ---: | --- |
| Setup | +0.211 | motor100 故障寄存器至 sys20 GPIO |
| Hold | +0.001 | trace_pipe_q[64] 至 HISTORY 的 B 窗口 RAM DI[3] |
| Recovery | +5.418 | guard 跳闸至 BREAK 捕获 |
| Removal | +0.475 | PLL 释放至 RTC 分频 |
| 最小脉宽 | +3.907 | Hall 输入同步 |

**最小 Hold 仅余 1 ps。** 本报告通过，不能推及重新布局的结果。单独的 motor100 同域最小 Setup 裕量为 +0.247 ns。若重建，重新检查所有时序项目，勿套用本次报告。

- 70 行 SDC 全部生效，28 组最大延迟与 28 组最小延迟均有报告路径。三路 ADC 输入、两路 ADC 输出和四个同步首级的 Setup/Hold 检查均通过。[ADC 与许可路径](verification/gowin/review_check_adc_paths.log)
- 19 个引脚名称、方向、位置、3.3 V 标准、上下拉及驱动配置符合 CST，含六路桥臂输出。此检查没有测量板外电平、实际驱动延迟与功率级关断。
- 综合保留 E203 未使用逻辑优化、忽略仿真显示等告警。bldc_adc_sync.sv 的两条 EX3791 对应计数加法进位截去。正常计数到 1999 和 4 分别回绕，未超出 11 位和 3 位。

[时序摘要](verification/gowin/review_ADC19_STA.log) · [时序路径](verification/gowin/e203_bldc_drive_2_1_tune_tr_content.html) · [引脚报告](verification/gowin/e203_bldc_drive_2_1_tune.pin.html) · [布局布线](verification/gowin/e203_bldc_drive_2_1_tune.rpt.txt) · [复核结果](verification/gowin/review_check_pnr.log) · [换相表核对](verification/gowin/review_check_cw.log)

Git 版将原始报告中的虚拟机工程目录改为相对路径，保留时序数值、引脚信息和位流原始字节。未收录本机配置、综合中间网表和构建会话日志。

## 固件一致性

原构建包核对了 232 个构建输入。归档时移除了 ELF 中含本机路径的调试信息，保留仿真所需的 `shadow` 符号，并更新 `primer25k_firmware.json` 中的 ELF 摘要。由该 ELF 重新导出的 15,272 字节 BIN 与原始 BIN 逐字节一致。`ram.hex` 的 2,048 个 64 位字和 SRAM 位流保持原样。ITCM 综合日志显示提取了 RAM，未从网表或位流反读程序内容。

在本目录运行 `sha256sum --check --quiet SHA256SUMS` 核对仓库文件。运行 `python3 -B tools/check_cw.py` 可复核固件、工程和换相表。

断电拆接，使用裸板、隔离电机和功率板。用 Programmer 的 SRAM Program 选择本次 .fs。串口 115200 8N1，关闭自动重发。逐条查询 `VERSION`、`STATUS`、`LIMITSTAT`，核对上电默认值。

```text
FW=J-DRIVE-2.1-TUNE BOARD=19 PWM=GUARDED PP=4 CAL=NO DT=100 LIM=160,240,600
STATE=IDLE TARGET=0 REF=0 RPM=0 VALID=0 CCR=0 FAULT=0
L1=160 L2=240 L3=600 RUN=160,240,600
```

继续参照[调参与验收](TUNE.md)和[上板检查](BENCH.md)。所有保护门限单位均为 ADC 码差，未通过本版实物校准。
