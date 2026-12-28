# J-DRIVE-1.8-VERIFY · Tang Primer 25K

**此工程可以驱动六路实际引脚。** 完成 FPGA 配置后，默认 HIN、LIN 均为 000，正逻辑、低电平关闭。`GUARD` 只启用保护。`START` 成功后会输出真实 PWM，直到停机或保护触发。`DRYRUN` 保留 8 拍内部演练，六路始终低。不要把旧的串口自动发送列表用于本版。

| 要做的事 | 入口 |
| --- | --- |
| 检查工程、固件与时序 | 本页命令 |
| 看实机版与内测版区别、检查当前硬件是否适合带载 | [上板检查](BENCH.md) · [测量边界](MOTOR.md) |
| 查回包、保护锁存与故障码 | [串口与寄存器](UART.md) |
| 看波形和仿真结果 | [GTKWave](WAVES.md) · [回归记录](VERIFICATION.md) · [调速曲线](verification/model_online.svg) |

本包包含源码、Gowin 工程、RTL、预编译 E203 固件、测试、仿真波形和日志。无本版布局布线、时序报告、下载位流或实机数据。沿用 4 极对和手转 Hall 顺序，换相表与编译镜像已比对，`CAL=NO` 保留。**仅凭零点与数字仿真无法确认启动电流、采样增益、功率级关断或带载可用性。**

## Ubuntu 虚拟机

共享目录只读也可。请在一个终端执行，避免使用旧版 impl 或先前生成的 .fs。

```bash
work=$(mktemp -d "$HOME/jdrive18.XXXXXX") &&
unzip -q "$HOME/bldc_share/BLDC_J_DRIVE_1_8_VERIFY.zip" -d "$work" &&
cd "$work/BLDC_J_DRIVE_1_8_VERIFY" &&
sha256sum --check --quiet SHA256SUMS &&
python3 -B tools/check_cw.py &&
python3 -B tools/configure_gui.py
```

1. 看到 `FIRMWARE CHECK PASS`、`BOARD CHECK PASS`、`PASS measured CW order` 后打开打印出的 `board19/e203_bldc_drive_1_8_verify.gprj`。核对顶层 `e203_primer25k_top`、器件 GW5A-25A / GW5A-LV25MG121NC1/I0、SystemVerilog 2017、CPU 配置脚复用 GPIO、包含目录 rtl/core 与 rtl/bldc。
2. 运行 Synthesize 和 Place & Route。也可从工程根目录用 `(cd board19 && gw_sh build_primer25k.tcl)`。若有读不到 ram.hex、引脚冲突或约束未生效等警告，先查原因。
3. 在工程根目录检查本次报告。

```bash
python3 -B tools/ADC18_STA.py
python3 -B tools/check_pnr.py
```

核对时钟 50、20、100 MHz 及 RTC，Setup、Hold、Recovery、Removal 和最小脉宽无负裕量。检查未约束路径、19 根引脚、ADC 的 4 条 I/O 和 6 条跨域约束，以及新增的 2 条 u_drive_sync 首级约束。脚本只能检查匹配到的报告项目。特别复核异步 BREAK 到输出的路径和板外延迟。不要用旧版本报告放行。

本次生成的文件应为 `board19/impl/pnr/e203_bldc_drive_1_8_verify.fs`。只在上述核查通过后做裸板核对。脚本不会访问串口或执行下载。

## 如何确认是新固件

- 工程的 ITCM 从 `../firmware/base/build/ram.hex` 初始化。已编译镜像 14,076 字节，填充后 2,048 个 64 位字。无需手工加入 C 或仿真文件。
- ram.hex 的 SHA-256 为 `bbf521412d9536cd63046de0d5093e6ac123b23f906ae38807742f96caf4f52b`。`tools/check_cw.py` 会同时核验源码、BIN、HEX、换相表、板级设置和联锁。此检查不直接读取 FPGA。
- 裸板串口 `VERSION` 应答 `FW=J-DRIVE-1.8-VERIFY BOARD=19 PWM=GUARDED PP=4 CAL=NO DT=100`。若看到旧版 HALL 刷屏、1.7、重启或版本不明，先解除功率供电，排查启动介质与复位。
- 自行修改固件后用 `python3 -B tools/build_firmware.py --prefix riscv-none-elf-` 重建。原始包内的记录仅对应随包固件与 RTL。
