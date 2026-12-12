# Tang Primer 25K：BLDC 项目的 E203 CPU 基础工程

建立日期：2026-12-12。来源为实验四最终 WFI 上板源码的独立副本。原版保存在 [压缩备份](../../archive/README.md)，实验四目录未修改。

**这是清理后的 CPU/SoC 基础工程，不是已经接好电机外设的完整 BLDC 工程。** 保留 E203 v1、18 MHz CPU/ICB、16 KiB ITCM、16 KiB DTCM、UART0、GPIO、PLIC、CLINT、复位和 WFI 能力。现有 100 MHz timer/PWM/CDC 模块仍独立维护在 [BLDC/rtl](../../rtl)，尚未接入本工程。

## 已移除与保留

移除 LED4 RTL、从 perips 到板级顶层的显示端口、12 根数码管信号及 GPIO0/1 按键的板级端口与 CST/SDC 约束；移除加减计数、回绕、按键消抖应用及相应主机测试/显示 TB。旧 ELF/BIN/HEX、旧位流、旧 PASS 日志没有带入当前工作副本。

原 LED4 地址 `0x10040000–0x10040fff` 现在明确返回 ICB 错误，支持背压和复位取消。它尚未分配给 BLDC；集成外设时再统一确定地址、IRQ 和译码。误访问不会因为端口悬空而永久等待。

不裁剪 CPU 指令集、32 个通用寄存器、存储器容量、乘除法、PLIC/CLINT，也不顺手删除原工程已有的其他外设源码。它们是否综合进电路由实际实例与连接决定。

当前板级端口仅 `clk50/E2`、`reset_btn/H11`、`uart_rx/B3`、`uart_tx/C3`。没有 PWM、Hall 或 Break 的电机板引脚，也没有新建 100 MHz 时钟。现阶段无电机运行功能。

## 文件入口

| 文件/目录 | 用途 |
|---|---|
| [板级顶层](rtl/boards/primer25k/e203_primer25k_top.v) | 50 MHz 输入、复位、UART；SoC 输出仍为 18 MHz |
| [外设层](rtl/core/e203_subsys_perips.v) | 保留已有外设；原显示窗口改为错误响应 |
| [main.c](firmware/base/src/main.c) | 最小 CPU 启动验证程序，后续替换为电机应用 |
| [timer_wait.h](firmware/base/src/timer_wait.h) | 通用 CLINT/临界区/WFI 方法，已去掉按键消抖常量 |
| [固件构建](tools/build_firmware.py) | 使用 GNU RISC-V/Newlib；Windows/Ubuntu 共用，不依赖旧 Eclipse makefile |
| [固件预检](tools/prepare_primer25k.py) | 容量、ELF、源码指纹及 HEX 一致性检查 |
| [RTL/SoC 验证](sim/run_checks.py) | 时钟、完整展开、CLINT、WFI、保留窗口及真实 CPU 启动 |
| [Gowin 工程](gowin_prj/e203_primer25k.gprj) | 仍沿用原工程名，但路径属于本独立副本 |

最小固件显式设置 `mtvec`，初始化 UART 和禁用状态的 PLIC，串口以 115200、8N1 输出 `BLDC_BASE_READY`；经历两次约 1.024 ms 的 CLINT/WFI 唤醒后输出 `BASE_TIMER_WFI_OK`，关闭测试定时中断并等待。没有按键计数或数码管访问，尚未启用 BLDC 中断。GPIO/PLIC 的电机事件链路需要后续接入并验证。

## Ubuntu 命令

在本目录执行，沿用此前的 `riscv-none-elf-` 裸机工具链（需要 Newlib `nano.specs`）、Python 3.10+、Icarus/VVP。

```bash
# 不依赖固件的 RTL 检查
bash build_ubuntu.sh rtl

# 生成本版 ELF、BIN、2048×64 bit 的 ram.hex 及指纹
bash build_ubuntu.sh firmware

# 重编本版固件并执行真实 CPU 的短启动验证
bash build_ubuntu.sh soc
```

各步必须退出 0；`soc` 最终还须出现 `PASS: CPU base boot`。这个测试验证当前基础程序，不是实验四完整验收，更不是电机验收。脚本有仿真超时，不生成全量波形。结果在 `verification/rtl/` 和 `verification/soc/`。

可用 `CROSS_COMPILE=/path/bin/riscv-none-elf- bash build_ubuntu.sh firmware` 指定工具链。固件路径已改为 `firmware/base/build/`，RTL 的 ITCM 读入路径也已同步，不能拿实验四 `ram.hex` 直接替代。

## Windows 编译与后续上板

```powershell
python tools/build_firmware.py --prefix C:/tools/riscv/bin/riscv-none-elf-
python sim/run_checks.py --soc
python tools/build_fpga.py --gw-sh C:/Gowin/IDE/bin/gw_sh.exe
```

工具路径按实际安装修改。脚本为 HDL/Gowin 创建独立英文临时目录。若 Windows 应用沙箱的临时目录过长，可将 `BLDC_BUILD_ROOT` 设置为一个已有的短英文可写目录，例如 `D:/build_tmp`。

Gowin 完成后，新产物放在 `verification/fpga/impl/`。位流和部分构建输出由仓库根目录的 `.gitignore` 排除。2026-12-12 构建记录对应的位流见[历史文件](../../verification/README.md#历史文件)。每次重新构建后都要复核新版本时序和管脚。不要用原来的 `D:/fpga/e203_primer25k` 入口编译此版本。

当前构建未接电机控制输出；接入 100 MHz 时钟、BLDC 寄存器/CDC、死区/Break、Hall、IRQ 及固件换相后，还需要完整 SoC 和实物验收。

整理范围、备份关系和启动复位补强见 [整理说明](../../doc/E203_CPU基础工程整理说明.md)。

## 本版验证记录

2026-12-12，Windows xPack GCC 13.3.0-2 编译通过，固件镜像 2812 字节；RTL/SoC 检查通过。真实 CPU 仿真校验 36 个 UART 字节、2 次定时中断和 90,767 个 WFI 周期，约 8.827 ms 仿真时间，本机墙钟耗时约 262 秒。原显示窗口测试为 31 次接收、30 次响应、1 次复位取消。

原始记录见 [SoC 汇总](verification/soc/summary.json)、[启动日志](verification/soc/soc_boot.log)。Gowin 的最新构建和时序结论分别见 [构建汇总](verification/fpga/summary.json)、[时序复核](verification/fpga/timing_review.json)。本轮未在 Ubuntu 实跑，也未下载新版本到开发板。

Gowin Education 1.9.11.03 综合及布局布线完成：9614 Logic、4233 FF、18 BSRAM、4 个 I/O；相较原版的 9767 Logic、4364 FF、18 BSRAM、18 I/O，分别减少 153 Logic、131 FF 和 14 个 I/O。Setup/Hold 违例均为 0，最差裕量分别为 +11.755 ns、+0.275 ns；Recovery/Removal 最差裕量也为正。此结果只对应本版 18 MHz CPU 工程。
