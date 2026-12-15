# 主系统BLDC外设的初步完善，中断的实现与Hall测量

[项目总览](../../README.md) · [SoC 接入](SoC.md) · [寄存器与接口](寄存器与接口.md) · [波形教程](../../sim/main_hall/wave_lab/README.md) · [验证记录](../../verification/README.md#主系统与-hall-反馈)

第 1 组主系统与第 3 组 Hall 反馈在 E203 仿真副本中联调，复用第 2 组的计数器、PWM 和死区 RTL。E203、PLIC 和电机外设都在 FPGA 内部，CPU 中断请求在片内传递。板级逻辑端口包括三路 Hall 输入、独立 Break 输入和六路驱动输出。**联合仿真保持功率输出关闭，尚未上板验证。**

## 模块层级

🟢 沿用已有模块　🟡 在仿真副本中适配　🔵 新增电机外设模块

```text
e203_primer25k_top                         🟡 FPGA板级顶层
└── e203_soc_demo                         🟡 SoC系统顶层
    ├── clk_unit                          🟡 时钟管理
    └── e203_soc_top                      🟡 SoC内部顶层
        └── e203_subsys_top               🟡 CPU子系统顶层
            └── e203_subsys_main          🟡 主系统
                │
                ├── e203_cpu_top          🟢 E203处理器
                │   └── CPU内部执行及访存模块
                │
                ├── e203_subsys_plic      🟢 外部中断控制器
                │   └── sirv_plic_top     🟢
                │       ├── sirv_plic_man 🟡 中断管理
                │       └── LevelGateway  🟢
                │
                └── e203_subsys_perips    🟡 外设系统
                    ├── sirv_icb1to16_bus 🟢 ICB总线分配
                    ├── UART              🟢
                    ├── GPIO              🟢
                    │
                    └── bldc_icb          🔵 电机外设顶层
                        ├── bldc_regs     🔵 寄存器
                        ├── bldc_cdc      🟢 跨时钟域
                        ├── bldc_cdc_sync 🟢 中断同步
                        └── bldc_core     🔵 电机域控制
                            ├── bldc_irq       🔵
                            ├── bldc_break     🔵
                            ├── bldc_hall      🔵
                            ├── bldc_speed     🔵
                            ├── bldc_timer     🟢
                            ├── bldc_pwm       🟢
                            └── bldc_deadtime  🟢 ×3
```

## 时钟分配

```text
             50 MHz 晶振
                  │
                 PLL
                  │
        ┌─────────┴─────────┐
        ▼                   ▼
      18 MHz             100 MHz
    clk_bus_i          clk_motor_i
        │                   │
        ├── E203            ├── bldc_timer    计数器
        ├── ICB             ├── bldc_pwm      PWM生成
        ├── PLIC            ├── bldc_hall     Hall采集
        ├── UART            ├── bldc_speed    测速
        └── bldc_regs       ├── bldc_irq      中断管理
                            ├── bldc_deadtime 死区控制
                            └── bldc_break    急停保护
```

[层级树](modules_tree.svg)和[模块分区图](modules_nested.svg)按工作分区组织，折叠部分透传层。完整例化路径见 [SoC 接入说明](SoC.md)。可编辑源文件包括[层级树 draw.io](modules_tree.drawio)和[分区图 draw.io](modules_nested.drawio)。

![模块分配和源码入口](modules_nested.svg)

## 第 1 组 · 主系统

| 层级 | 职责 | 代码入口 |
|---|---|---|
| 25K 板顶 | 保留 50 MHz 参考、复位和 UART，增加逻辑 Hall、Break 及输出端口 | [板顶](../../verification/main_hall/regression/soc_changes/rtl/boards/primer25k/e203_primer25k_top.v.diff) · [双路时钟](../../verification/main_hall/regression/soc_changes/rtl/boards/primer25k/clk_unit.v.diff) |
| E203 子系统 | 向下传递电机时钟和引脚，复用 CPU、ICB 和 PLIC | [子系统](../../verification/main_hall/regression/soc_changes/rtl/core/e203_subsys_main.v.diff) · [外设挂载](../../verification/main_hall/regression/soc_changes/rtl/core/e203_subsys_perips.v.diff) |
| BLDC 外设 | 在 O13 实现 32 位 ICB 从设备、可写影子、冻结提交、命令、快照与 STOP | [外设顶层](../../rtl/bldc_icb.sv) · [寄存器](../../rtl/bldc_regs.sv) · [地址和位定义](寄存器与接口.md) |
| 跨时钟域 | 配置和命令由 18 MHz 向 100 MHz 传输，状态快照反向，IRQ 单独同步 | [原 CDC](../../rtl/bldc_cdc.sv) · [原邮箱](../../rtl/bldc_cdc_mailbox.sv) · [同步器](../../rtl/bldc_cdc_sync.sv) |
| 电机域控制 | 组合已有计数器、三相比较、死区与新反馈模块，判断配置和动作是否有效 | [控制顶层](../../rtl/bldc_core.sv) · [原定时器](../../rtl/bldc_timer.sv) · [原 PWM](../../rtl/bldc_pwm.sv) · [原死区](../../rtl/bldc_deadtime.sv) |
| 中断及故障 | 锁存来源、屏蔽和写 1 清除，Break 先走硬件关断，再通知软件 | [中断](../../rtl/bldc_irq.sv) · [Break](../../rtl/bldc_break.sv) · [PLIC 接入与修复](PLIC.md) |
| 配套固件 | 机器模式启动、外部中断、读写寄存器、处理反馈 | [启动入口](../../firmware/main_hall/boot.S) · [主程序与 ISR](../../firmware/main_hall/main.c) · [驱动](../../firmware/main_hall/bldc_drv.c) · [常量与接口](../../firmware/main_hall/bldc_drv.h) |

### 从 Hall 跳变到 CPU 返回

`Hall 变化 → 100 MHz 域确认稳定码 → pending[1] → 已使能的 IRQ 电平 → 18 MHz 域同步 → PLIC 源 40 → CPU 外部中断`

CPU 先读取 claim 得到 40，再通过 O13 请求新快照。读 SNAP1 得到 2，表示 Hall 更新。软件处理后发 CLEAR_IRQ，等电机侧应答，再把 40 写回 complete。执行 `mret` 后，探针还会检查返回的指令地址和中断使能。若有更新的 Hall 序号，旧快照的清除请求会留下新事件，供下一次处理。

O13 是 ICB 总线窗口，40 是 BLDC 在 PLIC 中的中断源编号，11 是 CPU 机器模式外部中断的原因号。定时器周期、Hall 和 Break 共用源 40，分别由 SNAP1 的 bit 0、1、2 区分。

## 第 3 组 · Hall 相位与测速

| 模块 | 输入 | 交付给 CPU 的结果 |
|---|---|---|
| [bldc_hall.sv](../../rtl/bldc_hall.sv) | 三路异步输入、稳定时间、许可码掩码 | 双级同步、整码滤波、稳定码、样本有效、编码有效、16 位事件序号 |
| [bldc_speed.sv](../../rtl/bldc_speed.sv) | 确认跳变、合法标志、独立 100 MHz 自由运行计数器 | 两次真实跳变的间隔、有效位和超时标志 |
| [bldc_rpm](../../firmware/main_hall/bldc_drv.c) | 间隔、已核实的极对数 | 每电气周期 6 个相邻有效跳变时，可换算机械转速绝对值 |

初始稳定码用于建立位置。第一次真实跳变记录起点，第二次才能给出间隔。CPU 中断会合并，测速以硬件时间戳为准。两次有效间隔在本次联合仿真均为 **2228 tick，即 22.28 µs**，由测试台改变 Hall 的时刻决定。实际机械转速还需确认极对数及电机相序。

![从 Hall 到 CPU 完成应答的仿真记录](trace_hall.svg)

## 复现与判读

在仓库根目录使用 Python 3.10 或更新版本、Icarus Verilog 的 `iverilog` 和 `vvp` 运行。默认校验随附固件源码和镜像的 SHA-256，再启动仿真的 E203。

```powershell
python -B -X utf8 sim/main_hall/check.py
python -B -X utf8 sim/main_hall/wave_lab/run.py --browse
```

1. [联合回归](../../sim/main_hall/check.py)对照原版 PLIC 的已知故障，再检查适配版。运行结束时查看 `ALL CHECKS PASS`，并对照[回归记录](../../verification/main_hall/regression/summary.txt)。
2. [波形测试](../../sim/main_hall/wave_lab/run.py)检查配置提交、状态读回、CPU 中断返回、Hall 滤波和测速。运行结束时查看 `ALL REQUESTED CHECKS PASS`。无图形界面时可去掉 `--browse`。
3. 只查看已有结果时，克隆后在浏览器中打开 [waves/index.html](../../verification/main_hall/waves/index.html)。先看 04 的 Hall 中断，再看 03 的[四笔快照读回](../../verification/main_hall/waves/icb.csv)。在[周期与刹车波形](trace_events.svg)中检查清除中断后 Break 仍锁存、六路输出仍关闭。周期事件由测试台注入。

修改固件后，给两条命令分别加上 `--zig zig`，用 Zig 0.13 从当前源码重新编译。若 Zig 没有加入 PATH，将第二个 `zig` 换成可执行文件的完整路径。

## 源文件与验证边界

- 电机 RTL 统一放在 [rtl/](../../rtl/)，配套固件在 [firmware/main_hall/](../../firmware/main_hall/)。[prepare_soc.py](../../tools/main_hall/prepare_soc.py) 从 [E203 基础工程](../../soc/e203/README.md) 取得启用的源文件，在仿真副本中接入时钟、外设和 [PLIC 适配](../../tools/main_hall/fix_plic.py)。直接打开原 Gowin 工程仍是独立 CPU 基础版。
- [soc_changes/](../../verification/main_hall/regression/soc_changes/) 保存板顶、时钟、透传层、外设和 PLIC 的差异文件，供代码审阅。修改接线时更新生成脚本，重新运行回归。
- 测试固件只初始化反馈和中断。默认外设拒绝 START，板顶另有独立输出锁。原理图引脚、输入电平、有效码和换相表、极对数、保护边界、厂商 PLL、时序、CDC 物理约束与真实电机均待核实。此次未生成新位流。
- 本实现、图和仿真采用 AI 辅助。学生本人的设计、修改、复核与独立验证须据实记录，见[验收与记录](验收与记录.md)。
