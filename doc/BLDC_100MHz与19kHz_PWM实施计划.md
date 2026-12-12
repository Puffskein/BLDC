# 25K 电机计时域与 19 kHz PWM 实施计划

历史计划，以下参数与波形对应当时的 19 kHz 测试。当前项目按 [10 kHz 载波与采样计划](BLDC_100MHz与10kHz_PWM及采样计划.md) 推进。

本轮核对板卡、时钟方案与实际 timer/PWM 波形。当前板级工程仍为 18 MHz E203 基础版。以下 19 kHz 指标用作本项目的新载波目标。课程任务书规定 16 bit、最高计数频率 100 MHz、三种对齐和三组可调死区互补输出，未指定 19 kHz。既有 10 kHz 用例继续作为频率可配置的回归点。[课程任务书](2026-02.bldc_drv_实验要求.pdf)

## 板卡与时钟

- 上传的 `bldc_pwr_drv_25k_v1p0_sch.pdf` 与 doc 内的功率板图 SHA-256 完全一致。第一页左侧 J7 引出 U/V/W 各一对控制线，经隔离器和串联电阻到达三组 XJNG2102 的 HIN/LIN，再由 HO/LO 驱动各相桥臂。Dock 图另存为独立文件，可按第 1 页的扩展连接器核对脚号。核心板与 Dock 的资料入口见官方硬件页。[功率板图](<BLDC for 25k功率驱动板原理图.pdf>) · [Dock 底板图](Tang_Primer_25K_Dock_60033_Schematic.pdf) · [Sipeed 资料](https://wiki.sipeed.com/hardware/en/tang/tang-primer-25k/primer-25k.html)
- 工程从 E2 输入 50 MHz。现有 PLLA 配置的 VCO 为 900 MHz，CLKOUT0 除以 50 产生 18 MHz，RTC 是 18 MHz 再除以 512。本次建议在同一 PLLA 启用 CLKOUT1，取整数输出分频 9 得到 100 MHz。下一步用对应型号的 Gowin IP 配置器复核双输出、占空比和脉宽，并在布线报告中确认真实生成时钟。锁定资格继续由 50 MHz 参考时钟测量。[现有板级 PLL](../soc/e203/rtl/boards/primer25k/clk_unit.v) · [Gowin UG306 §5.2](https://cdn.gowinsemi.com.cn/UG306E.pdf)
- 电机域每 10 ns 运行一次。PSC 只决定主计数器何时前进一步。死区、关断状态和 CDC 接收器直接用 100 MHz，即使 E203 执行 WFI 或 PSC 改变也持续工作。三相共用一个 CNT，每相用独立的 CCR 比较。六步换相时固件另选供电相、回流相和悬空相。

## 定时器参数与波形

以现有 RTL 的端点计数规则计算，`f_step = 100 MHz / (PSC+1)`。左右对齐的 `f_PWM = f_step / (ARR+1)`，中心对齐且 ARR>0 时为 `f_step / (2×ARR)`。运行中的一次完整周期只产生一次周期事件。[timer 逐拍规格](BLDC_timer逐拍规格.md)

| 对齐 | PSC | ARR | CCR U/V/W（约 25%、50%、75%） | 实测周期 | 按仿真时基折算频率 |
|---|---:|---:|---|---:|---:|
| 左、右 | 0 | 5262 | 1316 / 2632 / 3947 | 5263 拍，52.63 µs | 19,000.570 Hz |
| 中心 | 0 | 2632 | 658 / 1316 / 1974 | 5264 拍，52.64 µs | 18,996.960 Hz |
| 左，另验可配置分频 | 1 | 2631 | 658 / 1316 / 1974 | 5264 拍，52.64 µs | 18,996.960 Hz |

建议先用第一行的左对齐配置，示波器用同一上升沿触发，容易比较三相脉宽。理论目标需要每周期 5263.157895 拍，固定整数周期会有量化误差，左/右为 +0.570 Hz，中心为 −3.040 Hz。实板容差还要计入参考时钟误差。若需要长期平均严格为 19,000 Hz，需另定频率误差与周期抖动指标。

左右对齐的原始占空比为 CCR/(ARR+1)，合法 CCR 可取 0 到 ARR+1。中心对齐的原始占空比为 CCR/ARR（ARR>0），合法 CCR 为 0 到 ARR。给占空比写寄存器时按当前模式四舍五入；改变 ARR 时重新计算三个 CCR，一次提交。0% 与 100% 的比较器测试范围和实际桥臂允许的占空比范围分别验收。

下图取自 Icarus VCD 的连续两次周期事件之间。中心对齐时计数从零点出发，图中左右两段高电平跨周期边界相连。图示三个比较器输出；仿真将三相都设为 PWM 并开启互补请求，从而能在同一帧独立检查三相。固件实际运行的六步动作由 Hall 决定。

![19 kHz 三相 PWM 比较波形](../verification/pwm_19k/pwm_19khz.png)

四组参数均逐拍比较 U/V/W 电平、互补请求及周期事件，每组连续三帧，共 12 帧通过。左/右示例的高电平拍数为 1316/2632/3947，中心示例为 1316/2632/3948。测试使用理想 100 MHz 时钟，覆盖到 hi_req/lo_req。死区后与隔离器后的脉宽需分别测量。[测试源码](../sim/tb_pwm_19khz.sv) · [运行记录](../verification/pwm_19k/run.log) · [VCD](../verification/pwm_19k/pwm_19khz.vcd)

在 Ubuntu 的 `exp/BLDC` 目录可复跑：

```bash
mkdir -p sim/build_timer
iverilog -g2012 -s tb_pwm_19khz -o sim/build_timer/pwm19.vvp \
  rtl/bldc_timer.sv rtl/bldc_pwm.sv sim/bldc_timer_pwm_harness.sv sim/tb_pwm_19khz.sv
(cd sim/build_timer && vvp pwm19.vvp +wave)
```

## 分步实施与验收

| 顺序 | 修改位置与接线 | 可判定的完成条件 |
|---|---|---|
| 1. 接入时钟、复位 | 在板级 `clk_unit.v` 引出 CLKOUT1。沿 `e203_soc_demo.v` 的时钟边界送到 BLDC 实例。50 MHz 资格检查通过后，在 M 域同步释放复位。保持 E203 的 18 MHz 与现有 RTC 启动等待。更新 `sim/primer25k/plla_test_model.v`、`tb_clock.sv`、`gowin_prj/primer25k.sdc` | 测到 10 ns 电机周期、约 55.556 ns CPU 周期和原 RTC 除数。外部复位/失锁立即撤输出许可，重新锁定后回到停机态。Gowin 有实际 100 MHz 寄存器负载，STA 列出三个既有时钟及 motor100，复跑 CPU 启动/WFI |
| 2. 建立软件到 PWM 的提交路径 | 在 18 MHz 的 perips 侧落实 ICB 译码和影子寄存器，核定地址与 IRQ。COMMIT 冻结整包，通过现有 `bldc_cdc` 邮箱交给 M 域 core。core 校验后，在 `update_slot_o` 对 timer/pwm 同拍给 `cfg_apply_i`，据此应答 APPLIED | CPU 写 PSC/ARR/CCR 后，可区分接收与生效。帧中写值不截短当前脉冲，三相在同一完整周期边界更新。PSC=0 每拍推进，PSC=1 每两拍推进。STOP 可取消在途配置；WFI 期间 PWM 仍连续 |
| 3. 单独实现每相死区 | 三份单桥臂状态机接 `hi_req/lo_req`。建议定义在 E0 撤旧管，新管最早在 E0+N 沿开通，期间双关，新目标撤销则取消待开通。用 12 bit 活动 DT_TICKS，停机设置。N=1 为 10 ns，N=50 为 500 ns（仿真例）。末级加输出许可、Break 异步关断与故障锁存 | 每相永不同开。覆盖两个翻转方向、N=0/1/最大值、请求短于死区、等待中反向/STOP/Break。改变 PSC 后死区绝对时间不变。解除急停后只经清故障和新 START 才能输出 |
| 4. 合入板级并做时序 | 板级文件清单引用唯一的电机 RTL。按综合网表端点约束 PLL 生成时钟、控制同步器与冻结总线路径。检查 100 MHz 的计数→比较→死区和请求→关断路径 | 集成顶层 setup/hold、复位 recovery/removal、相关时钟脉宽均核对；同步器第二级受本地时序检查。无空匹配时钟与 CDC 约束。以前的独立 timer 100 MHz 报告及 CPU 18 MHz 报告仅作对照 |
| 5. 核对六路功率接口 | 从扩展板 J7 各脚反查实际插接的 Dock 连接器和 FPGA 管脚，记录极性与上电、高阻默认态。先在功率级禁能条件下测六路控制波形，再在受控条件下测实际驱动时序，最后低占空比六步带电机 | 示波器对照软件设定、三相周期、两方向死区、STOP/Break 关断及清锁不自启。记录隔离延迟与上下管的实际关断裕量，确定板用最小死区、最小脉宽和可用占空比 |

XJNG2102 的 HO 与 HIN 同相，LO 与 LIN 反相。因此在驱动器输入处，双关是 HIN=0、LIN=1。内部 `hi_drive=0, lo_drive=0` 的状态经输出许可和板级极性转换后必须在驱动器处得到这对电平。功率图可见输入下拉和隔离器，配置期间 FPGA 引脚的高阻状态也应纳入第五步。实际允许的最小死区须由整条链路确定。[XJNG2102 手册第 4 页](https://xonstorage.blob.core.windows.net/pdf/ncepower_xjng2102_apr22_xonlink.pdf#page=4) · [功率板图](<BLDC for 25k功率驱动板原理图.pdf>)

当前已完成 19 kHz 参数与原始波形核对。下一实施节点为第 1 步。完整板级时序、ICB/中断集成、死区后波形及实物量测均列在后续阶段。
