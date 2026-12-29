# J-DRIVE-2.1-TUNE · Tang Primer 25K

**启动限流可以通过串口调整，无需为每次改值重新综合。** 阅读[调参与验收](TUNE.md)，先在隔离功率的裸板上核对读写和恢复默认。保留 600 码硬关断与连续受限 10 拍停机。[串口命令全集](UART.md)列出读回条件。

[本次高云验收记录、位流与报告](ACCEPTANCE.md)

**此工程可以驱动六路实际引脚。** 完成 FPGA 配置后，默认 HIN、LIN 均为 000，正逻辑、低电平关闭。`GUARD` 只启用保护。`START` 成功后会输出真实 PWM，直到停机或保护触发。`DRYRUN` 保留 8 拍内部演练，六路始终低。不要把旧的串口自动发送列表用于本版。

| 要做的事 | 入口 |
| --- | --- |
| 检查工程、固件与时序 | 本页命令 |
| 看实机版与内测版区别、检查当前硬件是否适合带载 | [上板检查](BENCH.md) · [测量边界](MOTOR.md) |
| 诊断启动后 FAULT=12，读 U/V/W 故障帧 | [三相故障记录](TRACE.md) |
| 查回包、保护锁存与故障码 | [串口与寄存器](UART.md) |
| 看波形和仿真结果 | [GTKWave](WAVES.md) · [回归记录](VERIFICATION.md) · [调速曲线](verification/model_online.svg) |

2.1 记录首次正确 Hall、PI 接管、到达 RUN、每拍限流和占空比请求。遇到异常先停机并隔离功率。保留逻辑供电，在下一次 GUARD、DRYRUN、复位或重新配置之前保存日志。优先读 STATUS、GUARDSTAT、ADCSTAT、STARTSTAT、STARTPEAK 和 LIMITLOG，再取 STARTLOG、TRACE、TRACEBAD、TRACEPEAK、HALL 与 HISTORY。逐条等待回包。用[离线三相采样页](tools/capture.html)查看沿用 2.0 格式的 HISTORY。预置样例来自仿真。

本目录含 2.1 的 RTL、固件、Gowin 工程、波形与离线测试结果。本次没有上板试转。沿用原来的 4 极对与 CW 换相表，CAL=NO。需要结合实测评估电流增益、采样窗口、功率级关断与起转能力。

## 在 Ubuntu 下核对仓库版本

从仓库根目录执行。第一组命令只读取文件，不需要安装 Gowin。

```bash
cd soc/e203_bldc_j_drive_2_1_tune &&
sha256sum --check --quiet SHA256SUMS &&
python3 -B tools/check_cw.py &&
python3 -B tools/ADC19_STA.py verification/gowin/e203_bldc_drive_2_1_tune_tr_content.html
```

[已构建的 SRAM 位流](verification/gowin/e203_bldc_drive_2_1_tune.fs)和[时序、引脚复核记录](ACCEPTANCE.md)独立存放。生成的工作目录 `board19/impl` 不随仓库分发。归档的最小 Hold 只有 0.001 ns，重新布局后要检查新报告。

## 重新构建

在上一步的 2.1 目录内运行 `python3 -B tools/configure_gui.py`，为本机生成包含目录配置。只打开本目录的工程文件，避免混入其他版本的同名模块。

1. 看到 `FIRMWARE CHECK PASS`、`BOARD CHECK PASS`、`PASS measured CW order` 后打开打印出的 `board19/e203_bldc_drive_2_1_tune.gprj`。核对顶层 `e203_primer25k_top`、器件 GW5A-25A / GW5A-LV25MG121NC1/I0、SystemVerilog 2017、CPU 配置脚复用 GPIO、包含目录 rtl/core 与 rtl/bldc。
2. 运行 Synthesize 和 Place & Route。也可从工程根目录用 `(cd board19 && gw_sh build_primer25k.tcl)`。若有读不到 ram.hex、引脚冲突或约束未生效等警告，先查原因。
3. 在工程根目录检查本次报告。

```bash
python3 -B tools/ADC19_STA.py
python3 -B tools/check_pnr.py
python3 -B tools/check_adc_paths.py
```

核对时钟 50、20、100 MHz 及 RTC，Setup、Hold、Recovery、Removal 和最小脉宽无负裕量。检查未约束路径、19 根引脚、ADC 的 4 条 I/O 和 6 条跨域约束，以及 2 条 u_drive_sync 首级约束。脚本只能检查匹配到的报告项目。特别复核异步 BREAK 到输出的路径和板外延迟。不要用旧版本报告放行。

本次生成的文件应为 `board19/impl/pnr/e203_bldc_drive_2_1_tune.fs`。只在上述核查通过后做裸板核对。脚本不会访问串口或执行下载。

## 如何确认是新固件

顶层板级文件开头沿用 1.9 的历史注释，时序汇总工具沿用 ADC19_STA.py 文件名。版本以本次工程、固件校验与上板 VERSION 为准。

- 工程的 ITCM 从 `../firmware/base/build/ram.hex` 初始化。已编译镜像 15,272 字节，填充后 2,048 个 64 位字。无需手工加入 C 或仿真文件。
- ram.hex 的 SHA-256 为 `afdfe71d88412e62a6b91976bef1656b4c0b4420e138641153bf93b7a1991914`。`tools/check_cw.py` 会同时核验源码、BIN、HEX、换相表、板级设置和联锁。此检查不直接读取 FPGA。
- 裸板串口 `VERSION` 应答 `FW=J-DRIVE-2.1-TUNE BOARD=19 PWM=GUARDED PP=4 CAL=NO DT=100 LIM=160,240,600`。若看到旧版 HALL 刷屏、旧版本号、重启或版本不明，先解除功率供电，排查启动介质与复位。
- 自行修改固件后用 `python3 -B tools/build_firmware.py --prefix riscv-none-elf-` 重建。归档记录仅对应本次固件与 RTL。
