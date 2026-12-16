# E203 + BLDC 完整 SoC · 合并版 Core 时序优化实验

**功能通过，完整 SoC 布局布线时序未通过。** [查看实测对比和问题定位](doc/acceptance.md) · [CPU 日志](verification/soc/tb_soc_bldc.log) · [跨域观测](verification/mailbox/mailbox.log)

文件夹名 core125 标记独立 Core 的验证版本。整机保持 CPU 18 MHz、电机域 100 MHz 和 PWM 10 kHz。这个独立工程面向 Tang Primer 25K，包含整套 E203 RTL、K 版 BLDC、双时钟接线、启动固件、测试台和 Gowin 工程。工程内的路径均从本目录解析，不再需要其他版本或 `prepare_soc.py` 生成副本。

**当前用途为片内自检。** 实际的 E203 CPU 执行 RISC-V 程序，内部 GPIO 模拟 Hall 与 Break。板顶仅引出时钟、复位和串口。第 5 阶段的仿真顶层已替换为四引脚板顶。此版本不可用于驱动电机。功能与时序结论分开列在[验收记录](doc/acceptance.md)。

## 从哪里开始看

|任务|入口|
|---|---|
|完整系统层级与 GPIO 回环|[接线和固件说明](doc/integration.md) · [板顶](rtl/boards/primer25k/e203_primer25k_top.v)|
|O13 地址和 PLIC 40|[外设层](rtl/core/e203_subsys_perips.v) · [PLIC 控制器](rtl/core/sirv_plic_man.v)|
|103 位配置、35 位命令、82 位快照|[外设顶层](rtl/bldc/bldc_icb.sv) · [寄存器表](doc/registers.md) · [Core 接口](doc/core.md)|
|CPU 程序|[main.c](firmware/base/src/main.c) · [bldc.h](firmware/base/src/bldc.h)|
|整机自检|[CPU 测试台](sim/tb_soc_bldc.sv) · [仿真日志](verification/soc/tb_soc_bldc.log)|
|FPGA|[工程文件](gowin_prj/e203_bldc_soc.gprj) · [Tcl 配置](gowin_prj/build_primer25k.tcl) · [时序复核](verification/fpga/timing_review.json)|

## 现有镜像和验证记录

本轮沿用上版已封装的 4308 字节自检程序，保留 ELF、BIN、ram.hex 及输入指纹。先在本目录运行下面命令，核对已保存的 16 组功能结果和相应的源文件。换用 Linux 时将 python 替换为 python3。

```sh
python -B tools/prepare_primer25k.py --check
python -B tools/check_results.py
```

固件源码、工具或镜像改变后应重新生成镜像，随后重跑整机验证。旧结果的哈希校验会正确报错。运行脚本会更新当前工程的构建和验证目录。

## Ubuntu

安装 Python 3.10 以上版本、Icarus Verilog 及 vvp，重新编译固件还需裸机 RISC-V GCC 与 Newlib nano.specs。默认前缀为 `riscv-none-elf-`。用 `CROSS_COMPILE` 可以设置完整工具链前缀。下面的命令可按需要分别执行。

```bash
# 检查封装、PLL 模型、WFI、CLINT、外设及 O13，编译整机测试台
bash build_ubuntu.sh rtl

# 只用随包镜像执行 CPU 端到端测试
bash build_ubuntu.sh cpu

# 从 C 和汇编源码重编，再执行全部 16 组测试
bash build_ubuntu.sh soc
```

最终应有 `PASS: E203 BLDC CPU`、`SOC PASS` 和 `PASS: 16 runs`。详细结果在 `verification/soc/`。单独的 rtl 和 cpu 分别写入 `verification/rtl/` 与 `verification/cpu/`。本次运行环境为 Windows，未在 Ubuntu 实跑。

## Windows PowerShell

用命令行打开这个目录。需要 Python、Icarus 和 vvp 在 PATH 中。只有固件重编需要 GCC。Windows 临时目录含中文或过长时，可把 BLDC_BUILD_ROOT 设为一个已存在的短英文目录，位置应在 rtl 和 sim 以外。

```powershell
# 直接使用已封装的镜像
python -B sim/run_checks.py --soc
python -B tools/check_results.py

# 修改 C 程序后重新编译，工具已在 PATH 时可省去 --prefix
python -B tools/build_firmware.py --prefix C:/tools/riscv/bin/riscv-none-elf-
python -B sim/run_checks.py --soc
```

## Gowin Designer

器件为 GW5A-LV25MG121NC1/I0。打开 `gowin_prj/e203_bldc_soc.gprj` 可以查看完整工程。复现本次构建优先用下列脚本，程序将预检固件并在独立英文路径构建。gw_sh 的路径按本机安装修改。

```powershell
$gw = 'D:/Gowin/Gowin_V1.9.11.03_Education/Gowin_V1.9.11.03_Education_x64/IDE/bin/gw_sh.exe'
python -B tools/build_fpga.py --gw-sh $gw
python -B tools/check_results.py --timing-only
```

`BUILT` 表示工具完成布局布线与位流生成。第二条 Python 命令重新读取报告，时序不满足时返回 2，资料缺失或与工程不符时返回 1。正式交付目录不包含可下载位流。不要拿实验四或 CPU 基线的位流替代本工程。

GUI 手工重建时需保持顶层 e203_primer25k_top、SystemVerilog 2017、include 路径 ../rtl/core、Use CPU as GPIO 及 Tcl 中的布局布线选项。编译清单内有 156 个 RTL 文件。不要额外导入旧版同名 BLDC 文件、通用 timer 或仿真 PLL 模型。


## 额外诊断

```sh
# 使用原固件和整机测试台，另挂三个只读观测器
python -B diagnostics/run_mailbox.py
# 复核归档中上版、当前及默认布局布线对照组的报告，输出 comparison.json
python -B diagnostics/compare.py
```

对比脚本只检查归档输入与结果的一致性。物理时序请看 `tools/check_results.py --timing-only` 的独立退出码。上版使用 `verification/previous`，本版继承旧工程设置的主实验使用 `verification/fpga`，另一次对照使用 `verification/default_options`。要重跑对照组，请在工程副本中将 `verification/default_options/build_primer25k.tcl` 复制到 `gowin_prj/` 后执行相同的 Gowin 构建命令。重跑会更新输出，建议在解压副本中进行。

保留各组报告和源文件指纹。报告中的临时构建根目录统一显示为 BUILD。没有附加下载文件，现有四个外部 IO 仅供片内回环实验。
