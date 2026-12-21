# Primer 25K 双输出 PLLA 与 10 kHz PWM 独立验证

2026-12-13　[交互波形](../verification/pll_pwm/waves.html) · [厂商模型仿真](../verification/pll_pwm/vendor/sim.log) · [停钟失锁测试](../verification/pll_pwm/fault/sim.log) · [布线后时序](../verification/pll_pwm/timing/summary.json)

**独立顶层已连接并通过两种模型的自检。** 现在测试平台只产生 50 MHz 参考时钟，PWM 的时钟来自同一颗 PLLA 的第二路输出。18 MHz 端保留系统时钟、复位和 RTC。测试平台使用 100 MHz 输出时钟提供本地配置和命令。E203 原工程、数据 CDC、配置包位宽、Hall、板级功率 IO 均未改动。

## 1. 时钟和复位的接线

```text
bldc_pwm_25k
├─ u_clk  /  bldc_pll_25k
│  ├─ 50 MHz → PLLA，VCO 900 MHz
│  │                ├─ CLKOUT0 ÷50 → 18 MHz → RTC ÷512
│  │                └─ CLKOUT1 ÷9  → 100 MHz ─────────┐
│  └─ 外部复位和 LOCK → 50 MHz 域连续资格检查           │
│                        ├─ 18 MHz 三级释放 → rst_sys_no
│                        └─ 100 MHz 三级释放 → rst_motor_no
└─ u_pwm / bldc_pwm_10khz  ← clk_motor_o、rst_motor_no
   ├─ 内置计数、三相比较、三组死区、异步 Break
   └─ hi_on_o[2:0] 和 lo_on_o[2:0] 逻辑导通量
```

- [时钟模块](../rtl/primer25k/bldc_pll_25k.v)以 50 MHz 输入驱动 PLLA。两个通道使用 VCO 分频输出，分频计算和 LOCK 检查依据 [Gowin UG306 第 5.2 节](https://cdn.gowinsemi.com.cn/UG306.pdf#page=78)及[表 5-12 的说明](https://cdn.gowinsemi.com.cn/UG306.pdf#page=81)。
- [独立顶层](../rtl/primer25k/bldc_pwm_25k.sv)直接将 100 MHz 与电机复位接到[现有 PWM](../rtl/bldc_pwm_10khz.sv)。18 MHz 不直接写 PWM。未来接入 SoC 时用一份时钟源统一供时，避免将本模块和原 CPU 的 `clk_unit` 串联或重复实例化。
- `rst_ni` 为低有效。时序夹具将 Dock 高有效按钮取反。失锁或复位异步清除资格标志和两路复位释放链。输出时钟停止时，只要 LOCK 确实拉低，RTL 仍可撤销输出许可。
- 恢复时先经 50 MHz 的两级同步，再完整计数 100,000 个参考周期，至少 2 ms。两路时钟分别用三个本地上升沿释放复位。PWM 再执行原有两拍释放，`release_done_o=1` 时仍处于锁存关断状态。
- 失锁或复位会清空有效配置。保持 START、CLEAR 为低并采样后，发新 CLEAR，再提交合法配置，确认生效后显式 START。Break 也关断并锁存，但保留上次有效配置且不重置 PLL。两者都禁止自动重启。

## 2. 实际检查

[自检平台](../sim/primer25k/tb_bldc_pwm_25k.sv)在两种模型上执行相同的计时、输出及恢复检查。厂商模式直接编译安装目录中的 GW5A `prim_sim.v`，无需修改厂商库。故障模式仅编译[可暂停时钟的模型](../sim/primer25k/plla_fault_model.v)。这两个 PLLA 定义不能同时加入工程。

| 检查 | 仿真结果 |
|---|---|
| 时钟 | 1000 个电机周期共 10,000.000 ns。180 个系统周期共 10,000.080 ns，差异来自 1 ps 仿真精度。RTC 连续三个周期各为 512 个系统周期 |
| 上电、重锁和外部复位 | 每套测试均经历 3 次完整释放。连续资格计数在中断后重新开始。参考时钟暂停期间不计入锁定时间 |
| K=5000，左对齐 | 平均计数率 100 MHz，帧内推进 10,000 步 |
| K=3750，中心对齐 | 平均计数率 75 MHz，帧内推进 7,500 步 |
| K=2500，右对齐 | 平均计数率 50 MHz，帧内推进 5,000 步 |
| 输出 | 上面三种组合各测 3 帧。每套共 9 帧、18 个稳定输出上升沿间隔，均为 10,000 个电机时钟即 100 μs。六路逻辑无同桥臂重叠 |
| 失锁 | 在三路上管逻辑为高且有配置等待时注入 2 ns 的 LOCK 低脉冲。厂商模式仅强制 LOCK 线，故障模式同时停住参考、系统和电机时钟。两套均关断，恢复后旧命令、旧配置不能启动 |
| Break 和复位 | Break 后要重新清锁、启动。三路下管逻辑为高时另测外部复位，旧配置清空，重新配置后可运行 |

[波形查看器](../verification/pll_pwm/waves.html)提供两套数据、四个时间窗口。三相视图是 K=5000 左对齐，比较占空比为 25%、50%、75%。U 相死区窗口可见上管关闭到下管开通相隔 30 ns，即 3 拍。该值仅用于验证。VCD 有选择地记录首组帧与失锁窗口，其余时间以自动断言和日志为准。

厂商仿真编译时 Icarus 在 [Gowin 模型内给出常量敏感列表警告](../verification/pll_pwm/vendor/compile.log)。已核对两个实际输出周期、帧长及复位流程。模型仿真不测量模拟锁相、晶振抖动或器件最小可捕获脉宽。

## 3. 独立布局布线

器件 GW5A-LV25MG121NC1/I0，Gowin V1.9.11.03 Education。使用[时序顶层](../syn/bldc_pwm_25k_timing_top.sv)与[专用 SDC](../syn/pwm_25k.sdc)，从 E2 约束 50 MHz，按真实 PLLA 两个输出建立 18 MHz 和 100 MHz 生成时钟。12 项约束全部生效。仅对外部复位按钮设置例外。

| 最差建立裕量 | 最差保持裕量 | Recovery | Removal | 最小脉宽裕量 | 建立 / 保持违例 |
|---:|---:|---:|---:|---:|---:|
| +0.412 ns | +0.178 ns | +0.472 ns | +0.278 ns | +3.503 ns | 0 / 0 |

含串行激励与观测逻辑使用 1 个 PLLA、681 Logic、349 Register。[原始时序报告](../verification/pll_pwm/timing/pwm_25k.tr) · [资源报告](../verification/pll_pwm/timing/pwm_25k.rpt.txt) · [夹具工程](../syn/pwm_25k.gprj)

**这个夹具只用于时序检查。** 未接 E203、引脚极性转换和功率板。LOCK 仍为高时的单独时钟停摆没有额外看门狗。仿真注入的 2 ns 脉冲不构成硬件响应时间承诺。实际失锁指示行为、异步路径时延、功率板最小死区和失效保护仍需后续验证。

## 4. 复现

从仓库根目录运行。每条检查独立更新自己的证据。无 Gowin 时第一条即可验证可控时钟和故障路径。Windows 上请按实际安装位置设置 $ide。

```powershell
python sim/run_pll_pwm.py
$ide = 'D:/Gowin/Gowin_V1.9.11.03_Education/Gowin_V1.9.11.03_Education_x64/IDE'
python sim/run_pll_pwm.py --prim-sim "$ide/simlib/gw5a/prim_sim.v"
python sim/run_pll_pwm.py --gw-sh "$ide/bin/gw_sh.exe"
python sim/plot_pll_pwm.py
python tools/check_project.py
```

Ubuntu 下使用 `python3 sim/run_pll_pwm.py`，需要 Icarus 的 `iverilog` 和 `vvp`。可选的厂商仿真和布局布线分别将 `--prim-sim` 和 `--gw-sh` 指向 Linux 安装目录。运行环境的临时目录应使用纯英文路径。两套 VCD 齐备后可运行 `python3 sim/plot_pll_pwm.py` 重建波形页面。此次实跑环境为 Windows。
