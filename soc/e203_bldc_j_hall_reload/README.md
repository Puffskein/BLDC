# E203 BLDC J 版与串口命令

基于 `feat/soc-j-hall-reload` 的 `0a0134e`，保留 J 版的 Hall 有效性判断、PWM 重载、两级复位同步与 S2 异步关断。新增 E203 串口命令固件、ITCM 镜像、双向收发测试和波形工具。源文件对应关系见 [lineage.json](doc/lineage.json)。

**先看 [串口验证步骤](doc/uart.md)。** 5 脚工程在内部完成自检。19 脚工程要由外部提供指定的 Hall 和 S2 序列。六路 HIN/LIN 默认高阻。串口阶段保持 BREAK 故障锁存。`RPM` 只保存目标值，尚未接入软启动或闭环控制。

- 合并前的 J 版时序结果见 [原始报告](doc/performance.md) 和 [按策略配对的 H/J 数据](verification/fpga_f/paired.csv)。[原始数据表](verification/fpga_f/comparison.csv) 每版五行。[统计](verification/fpga_f/stats.json) 只计算 J。沿用 fpga_f、boundary_f 的目录名。
- H 到 J 的两个 RTL 改动是 [bldc_hall.sv](rtl/bldc/bldc_hall.sv) 和 [bldc_pwm_10khz.sv](rtl/bldc/bldc_pwm_10khz.sv)。[H/J 差异](doc/H_to_J.diff)、[H 的基准](doc/h_baseline) 和 [来源](doc/lineage.json) 可用于复核。G_to_H.diff 和 g_drive19 只作历史参考。
- [19 脚 Gowin 工程](board19/e203_bldc_soc.gprj) 使用 [板级顶层](board19/e203_primer25k_top.v)、[接线表](board19/wiring.csv)、[CST](board19/primer25k.cst) 和 [SDC](board19/primer25k.sdc)。gowin_prj 的 5 脚入口用于内部自检。
- [H 版参考 RTL](diagnostics/h_reference) 与 [逐拍监视器](diagnostics/apply_monitor.svh) 只用于仿真。不要把 diagnostics、sim、boundary 中的参考文件或测试平台加入综合清单。

## 快速核验

从本目录运行。下列三条命令核对当前固件、功能测试日志和源文件校验值，不要求安装 Gowin。

```powershell
python -B tools/prepare_primer25k.py --check
python -B tools/check_results.py
python -B board19/compare.py --functional
```

本次合并在理想 PLL 模型下复测 5 脚和 19 脚 SoC、定向仿真、邮箱与复位。其余未受影响的 H/J 对照和边界测试沿用原记录。`verification/fpga_f` 保留原 J 版时序报告，原厂商 PLL 仿真日志可在提交 `0a0134e` 查看。新固件变更了 `ram.hex`，需重新跑完五组布局布线后才能用时序审核和汇总命令。

## Windows 复现

在此 SoC 目录下运行。依赖 Python 3.10 以上和 Icarus Verilog。厂商模型和布局布线另需 Gowin。修改 C 源码后先运行 `python -B tools/build_firmware.py`，工具链路径设置见 [串口说明](doc/uart.md)。重新执行会更新同名报告，建议在工程副本中操作。临时目录请选可写的纯英文路径。每条命令成功后再进行下一步。

```powershell
$env:PYTHONUTF8 = "1"
$env:BLDC_BUILD_ROOT = Join-Path $env:TEMP "bldc_j"
New-Item -ItemType Directory -Force -Path $env:BLDC_BUILD_ROOT | Out-Null
$env:TMPDIR = $env:BLDC_BUILD_ROOT
$ide = "D:/Gowin/Gowin_V1.9.11.03_Education/Gowin_V1.9.11.03_Education_x64/IDE"
python -B tools/prepare_primer25k.py --check
python -B diagnostics/run_apply.py
python -B diagnostics/run_hall_reload.py
python -B diagnostics/run_board_reset.py
python -B sim/run_timing.py --soc
python -B boundary/run.py . --out verification/boundary_f
python -B diagnostics/run_limits.py
python -B diagnostics/run_slot.py
python -B diagnostics/run_f.py
python -B diagnostics/run_mailbox.py
python -B board19/run.py --suite all
# 可选，用厂商 PLL 复测并替换 external_soc 记录
# python -B board19/run.py --suite soc --vendor "$ide/simlib/gw5a/prim_sim.v"
python -B tools/check_results.py
python -B board19/compare.py --functional
```

负向测试仅改动临时副本。verification/hall_reload 中五组注入测试的 FATAL 为故意注入错误后的预期结果，应当同时看到 5 项 DETECTED 和汇总 PASS。

## 五组完整 SoC 布局布线

```powershell
python -B board19/sweep.py --gw-sh "$ide/bin/gw_sh.exe"
python -B board19/review.py
python -B board19/compare.py
python -B board19/motor_arcs.py
```

首条命令默认依次跑五组。只跑一组可在命令末尾加 `--case p1r1`，其余可选 p2r1、p3r1、p4r1、p1r2。每组单独保存实际 Tcl、源文件散列和布线报告。脚本不调用下载器。核对全部五组请保留同一套源码和固件。审核脚本会检查 19 脚顶层参数、管脚、时钟、约束及 H 至 J 的输入差异。

`review.py` 写出各组结果，正常 STA 不通过时以 2 退出。若已写出完整五组结果，可继续运行 `compare.py` 汇总未通过的组合。判定 1 ns 目标请看 comparison.csv 的 target_1ns 列。工具构建成功和 1 ns 目标分别统计。

## Ubuntu 仿真入口

```bash
sha256sum -c SHA256SUMS
command -v python3 iverilog vvp riscv-none-elf-gcc
python3 -B diagnostics/run_hall_reload.py
bash build_ubuntu.sh all
```

本次实跑环境为 Windows。Ubuntu 的 all 会重编固件，板级测试默认用仿真 PLL。若要对照厂商模型，需另外提供对应的 GW5A prim_sim.v。若重编得到的 ram.hex 发生变化，应重新做布局布线并更新对照基线，原始输入散列检查会提示差异。
