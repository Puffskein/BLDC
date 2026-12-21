# 合并版 BLDC Core 的 125 MHz 独立时序验证

2026-12-16 · Tang Primer 25K · GW5A-LV25MG121NC1/I0 · Gowin V1.9.11.03 Education

**合并版 `bldc_core` 在 8.000 ns 约束下通过布局布线。** 最差建立余量 +0.027 ns，保持余量 +0.175 ns，建立和保持违例端点均为零。另一次保持 100 MHz 的实验把建立时间的不确定度从 0.200 ns 提高到 2.200 ns，扣除额外 2.000 ns 后仍剩 +0.027 ns。建议把 125 MHz 用作独立 Core 的验收条件，实际电机时钟继续使用 100 MHz。

## 这次验证了什么

原始 RTL 直接取自当前 `soc/e203_bldc/rtl/bldc/` 的八个文件。包含 K 控制的定频 PWM、同学的 Hall 和测速逻辑、IRQ、Break、故障、相位命令和配置仲裁。顶层接口仍为 103 位配置、82 位快照、命令和响应、STOP、IRQ、Hall、Break 及六路内部导通请求。换相表由固件负责。原始文件的 SHA-256 在 [来源清单](reference/soc_sha256.json) 中。验证环境沿用了 `integration/core100` 的测试和独立时序顶层。

- [优化版入口](rtl/bldc_core.sv) 和 [完整源文件清单](rtl/files.f) 用于后续评审。只编译 `rtl/`。若要迁移，请将下表四个文件作为一组在副本内替换，并验证另外四个文件与基线一致。
- [合并版基线](reference/rtl/bldc_core.sv) 与优化版使用相同模块名。对比脚本只在临时目录重命名基线，不要递归编译整个工程。
- [独立时序顶层](syn/bldc_core_timing_top.sv) 以寄存器发送激励并采集全部输出。结果含测试寄存器，未包含 E203、18 MHz ICB、CDC、PLIC、板上 PLL、实际驱动电路及引脚负载。该顶层不用于下载。
- 电机域每帧仍为 10,000 个物理时钟，100 MHz 对应 100 µs 和 10 kHz。若真正改用 125 MHz，会变成 80 µs 和 12.5 kHz，死区、Hall 滤波、测速和超时的时间尺度也会改变。本次没有修改板级时钟或旧工程。

## 同一套时序测试环境的结果

单位为 ns。每行均独立综合、布局和布线。下表列出建立与保持违例的端点数。点击实验名可查看 Gowin 原始时序报告。

| 实验 | 周期 | 建立余量 | 保持余量 | 恢复 / 移除余量 | 违例端点 | 结果 |
|---|---:|---:|---:|---:|---:|---|
| [原合并版 100 MHz](reference/verification/core/timing/100/core.tr) | 10.000 | +0.211 | +0.175 | +6.311 / +0.296 | 0 / 0 | 通过 |
| [原合并版 125 MHz](reference/verification/core/timing/125/core.tr) | 8.000 | −0.637 | +0.175 | +4.311 / +0.296 | 246 / 0 | 未通过 |
| [优化版 100 MHz](verification/core/timing/100/core.tr) | 10.000 | +0.134 | +0.175 | +6.275 / +0.295 | 0 / 0 | 通过 |
| [优化版 100 MHz，另留 2 ns](verification/budget/core.tr) | 10.000 | +0.027 | +0.175 | +4.272 / +0.295 | 0 / 0 | 通过 |
| [优化版 125 MHz](verification/core/timing/125/core.tr) | 8.000 | +0.027 | +0.175 | +4.272 / +0.295 | 0 / 0 | 通过 |
| [探索 130 MHz](verification/core/timing/130/core.tr) | 7.692 | −0.229 | +0.175 | +3.964 / +0.295 | 64 / 0 | 未通过 |
| [探索 135 MHz](verification/core/timing/135/core.tr) | 7.407 | −0.514 | +0.175 | +3.679 / +0.295 | 147 / 0 | 未通过 |

125 MHz 这一轮的报告 Fmax 为 125.416 MHz。最差路径位于 PWM 计数器寄存器之间，最小脉宽余量 +2.488 ns。[资源报告](verification/core/timing/125/core.rpt.txt) 给出 1,132 Logic、803 个寄存器（含 3 个 I/O FF），原合并版为 1,143 和 789。测试环境不变，差值为 −11 Logic、+14 个寄存器。

**怎样读余量。** 普通 100 MHz 编译得到 +0.134 ns，略低于原版 +0.211 ns。不同目标会改变布局布线，不能把 125 MHz 编译的余量直接套到普通 100 MHz 的结果上。需要明确保留 2 ns 时请用 [预算测试](syn/run_budget.py)，它只在临时副本加严建立约束。[125 MHz SDC](verification/core/timing/125/timer_pnr.sdc) 和 [100 MHz 预算 SDC](verification/budget/timer_pnr.sdc) 均保留原 I/O 延时、0.100 ns 保持不确定度和唯一外部异步复位例外，无新增假路径或多周期路径。表中恢复和移除仅针对工具已分析的路径，外部复位释放和异步输入的物理可靠性仍需在系统级检查。

## 四处 RTL 改动

| 文件 | 优化 | 时序语义 |
|---|---|---|
| [bldc_hall.sv](rtl/bldc_hall.sv) | 提前保存连续样本是否已足够，发布时同时锁存有效性 | N=0 或 1 接受首个有效采样，N≥2 要求当前码匹配且已有 N−1 次连续采样。两级同步和发布拍保持不变 |
| [bldc_pwm_10khz.sv](rtl/bldc_pwm_10khz.sv) | 在配置等待拍预查 K、CCR 和运行限制。用带偏移的余数符号位判断计数使能，独立接收各桥臂取消信号 | Core 握手后必须保持配置至完成。当前拍的 STOP、故障和 Break 仍优先。直接使用 PWM 时默认关闭预查和各桥臂取消模式 |
| [bldc_core.sv](rtl/bldc_core.sv) | 利用匹配命令要求 Hall 未更新且码有效的条件缩短授权逻辑。相位有效时预装截止计数，Hall 更新和变更桥臂独立撤销 | 旧目标当拍失效，再次 Hall 更新不能续期。配置、快照及命令的外部握手没有加拍 |
| [bldc_deadtime.sv](rtl/bldc_deadtime.sv) | 目标和导通寄存器直接响应撤销，宽计数器单独执行装载和递减 | 无效目标时内部计数值可保留。下次合法请求必重新装载完整死区，旧目标不能提前导通 |

运算依据为 `B = R − (5000 − K)`，原余数 R 在 0 至 4999 之间。合法 K 为 2500 至 5000，所以 B 在 −2500 至 4999 之间，14 位补码足够。B 非负时计数步进并减去 5000−K，否则加 K。每 10,000 拍恰好步进 2K 次。K 只改变计数使能密度。

## 验证和复现

在本目录运行，Python 3.10 及以上、Icarus Verilog 的 `iverilog` 和 `vvp` 需要位于 PATH。第一条只复核归档，第二至五条可在 Windows 或 Ubuntu 重新仿真和做数学检查。

```sh
python -B -X utf8 syn/review.py
python -B -X utf8 sim/run.py --waves
python -B -X utf8 sim/negative.py
python -B -X utf8 sim/compare.py
python -B -X utf8 sim/check_math.py
```

Ubuntu 上若没有 `python` 别名，请使用 `python3`。查阅 [功能回归](verification/sim/summary.json)、[错误注入](verification/sim/negative.log)、[逐拍对比](verification/comparison/summary.json)、[数学检查](verification/math.log) 和 [联合波形](verification/sim/joint.vcd)。

- 四组原有回归通过。覆盖三种对齐、K 变化、10,000 拍周期、六步交接、死区、旧命令、Hall 序号回绕、超时、同拍冲突、停钟 Break 及重新使能。六种错误注入全部被检出。
- 优化版和合并基线在同一激励下逐拍比较 13 个输出端口及内部关键事件，共 387,098 拍。Hall 和死区模块另比对 258,741 拍，含滤波极值 65535、死区极值 4095、短脉冲和撤销后重试。这是动态对比，未做形式等价证明或带布线延迟的门级仿真。
- 数学脚本独立遍历 2,501 个 K 各一帧，逐拍校验累计步数。RTL 联合仿真抽取 K=2500、3333、3750、5000。
- [双时钟兼容性](verification/peripheral/summary.json) 在临时副本上运行 11 组外设回归及 E203 O13 和 PLIC 测试，涉及五组时钟相位、复位恢复、三类中断。该项未运行 CPU 固件。复现需现有 BLDC 根目录下的 `integration/periph18_100` 与 `soc/e203`，在默认目录执行 `python -B -X utf8 sim/check_periph.py`，单独解压时可追加 `--bldc <BLDC根目录>`。

在 Windows PowerShell 中重跑 Gowin。请使用英文临时路径。脚本在临时目录生成时序顶层工程，随后写入 verification。每次会更新对应报告，若要保留原始证据请在解压副本内运行。

```powershell
$gw = 'D:/Gowin/Gowin_V1.9.11.03_Education/Gowin_V1.9.11.03_Education_x64/IDE/bin/gw_sh.exe'
python -B -X utf8 syn/run_core_timing.py --mhz 100 125 --gw-sh $gw
python -B -X utf8 syn/run_budget.py --gw-sh $gw
python -B -X utf8 syn/review.py
```

直接打开 `syn/core.gprj` 仅对应原始综合模板。必须通过上面的脚本生成带寄存器测试顶层和对应周期的布局布线工程。探索目标 130、135 MHz 单独运行会返回非零退出码，保留这些数据是为了说明边界。正式 SoC 仍需单独收敛跨域、PLL 复位和系统布线时序。
