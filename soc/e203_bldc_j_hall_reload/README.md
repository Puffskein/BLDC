# E203 BLDC J 版 · Hall 有效性与 PWM 重载

J 版直接派生自 H 版。两级复位同步器、异步关断和固件保持原样。计数器的有效重载时刻、10 kHz 完整周期、配置提交和拒绝握手不增加延迟。I 版的第三拍复位分组没有引入本工程。

**默认 HIN/LIN 六路高阻。** 完整输出只在临时的 19 脚评估工程和仿真中启用。工程内没有 FPGA 位流。固件是规定 Hall 序列和 Break 的自检程序。本次未接电机或下载上板。

- 结果见 [实测报告](doc/performance.md) 和 [按策略配对的 H/J 数据](verification/fpga_f/paired.csv)。[原始数据表](verification/fpga_f/comparison.csv) 每版五行。[统计](verification/fpga_f/stats.json) 只计算 J。沿用 fpga_f、boundary_f 的目录名。
- 本轮的两个 RTL 文件是 [bldc_hall.sv](rtl/bldc/bldc_hall.sv) 和 [bldc_pwm_10khz.sv](rtl/bldc/bldc_pwm_10khz.sv)。[H/J 差异](doc/H_to_J.diff)、[H 的基准](doc/h_baseline) 和 [来源](doc/lineage.json) 可用于复核。G_to_H.diff 和 g_drive19 只作历史参考。
- [19 脚 Gowin 工程](board19/e203_bldc_soc.gprj) 使用 [板级顶层](board19/e203_primer25k_top.v)、[接线表](board19/wiring.csv)、[CST](board19/primer25k.cst) 和 [SDC](board19/primer25k.sdc)。gowin_prj 的 5 脚入口用于内部自检。
- [H 版参考 RTL](diagnostics/h_reference) 与 [逐拍监视器](diagnostics/apply_monitor.svh) 只用于仿真。不要把 diagnostics、sim、boundary 中的参考文件或测试平台加入综合清单。

## 快速核验

已解压的归档可直接检查结果，无需重新跑布局布线。请先保存归档副本，重跑会替换同名结果。

```powershell
python -B tools/check_results.py
python -B board19/compare.py --functional
python -B board19/review.py
python -B board19/compare.py
python -B board19/motor_arcs.py
```

## Windows 复现

根目录下运行。依赖 Python 3、Icarus Verilog 12 及 Gowin Education 1.9.11.03。实测复用 H 的 20 MHz 固件镜像。重新执行会更新同名报告，建议在工程副本中操作。临时目录请选可写的纯英文路径。每条命令成功后再进行下一步。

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
python -B sim/run_checks.py --soc
python -B sim/run_timing.py
python -B boundary/run.py . --out verification/boundary_f
python -B diagnostics/run_limits.py
python -B diagnostics/run_slot.py
python -B diagnostics/run_f.py
python -B diagnostics/run_mailbox.py
python -B board19/run.py --suite pads
python -B board19/run.py --suite soc --vendor "$ide/simlib/gw5a/prim_sim.v"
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
