# BLDC 基础版的目标架构和当前接线

> 后续独立验证已完成 [双输出 PLLA 接 PWM](BLDC_双输出PLL与PWM.md)。下图中的板级缺口仍指 E203 主工程。新增独立顶层没有连接 CPU、数据 CDC 或功率板，也没有确定跨域配置包宽度。

2026-12-13　[切换查看五张图](architecture/index.html) · [编辑框图](architecture/BLDC_blocks.drawio) · [编辑例化树](architecture/BLDC_hierarchy.drawio)

**目前的电机控制核能独立接收命令并产生六路逻辑输出。** 测试平台扮演了上游控制器。CPU、跨时钟域通信和电机控制核各有独立代码，三者还没有接成一个可由固件操作的外设。

[![目标与现状对照](architecture/comparison.png)](architecture/comparison.svg)

| 读图目的 | 目标 | 当前 |
|---|---|---|
| 沿信号看数据从哪里来、到哪里去 | [目标嵌套框图](architecture/target.svg) | [当前嵌套框图](architecture/current.svg) |
| 沿例化关系找每个模块的父级与实例名 | [目标例化树](architecture/tree_target.svg) | [当前例化树](architecture/tree_current.svg) |

框图的箭头表示信号或事务流向，双向箭头包含握手或应答。例化树只表示父子关系。点击 SVG 中的模块名可以定位源码，规划项链接到设计依据。SVG 采用工程相对路径，draw.io 源文件链接指向本机工作区。

## 目标怎样形成控制闭环

1. **软件选相。** Hall 引脚进入电机域。Core 更新样本和序号，置位相应中断。中断电平跨域后送 PLIC，固件读取冻结快照，按实际电机的六步表计算动作，再发送带 Hall 码和序号的 `SET_PHASE`。相序表与电机型号仍需确认。
2. **软件提交，硬件执行。** E203 通过 ICB 写寄存器。寄存器保存可写影子和一份冻结配置，CDC 负责请求与应答。Core 验证命令，PWM 在完整帧边界装载运行中允许修改的 K 和三相 CCR。换相独立于帧末。每一相的上下管请求都经过独立死区和输出许可。
3. **保护有独立通路。** STOP 用独立电平握手。外部 Break 直达关断路径，异步屏蔽并锁存。复位和 PLL 失锁也需覆盖最终输出。板级 IO 负责把逻辑导通值转换成实际电平。引脚极性、失锁联动、死区下限仍需板级验证。

## 代码实际接到哪里

| 跟踪入口 | 源码里的事实 | 对集成的影响 |
|---|---|---|
| [25K 工程清单](../soc/e203/gowin_prj/e203_primer25k.gprj) 和 [板级顶层](../soc/e203/rtl/boards/primer25k/e203_primer25k_top.v) | 顶层只引出晶振、复位、UART。[clk_unit](../soc/e203/rtl/boards/primer25k/clk_unit.v) 仅使能 PLLA 的 CLKOUT0，产生 18 MHz，并派生 RTC | 电机仿真的 100 MHz 由 TB 提供。板级还要生成 100 MHz、分发时钟和复位，接 Hall、Break 及六路输出 |
| [e203_subsys_main](../soc/e203/rtl/core/e203_subsys_main.v) 与 [e203_subsys_perips](../soc/e203/rtl/core/e203_subsys_perips.v) | main 下 CPU、PLIC、perips 同级。perips 的 O13 窗口 `0x10040000–0x10040FFF` 固定返回错误 | 需接 ICB 从端、确认地址和 IRQ 号，单独把中断送回 PLIC。不能把 O13 当成已分配给 BLDC 的地址 |
| [bldc_cdc](../rtl/bldc_cdc.sv) 与 [邮箱](../rtl/bldc_cdc_mailbox.sv) | 已有配置、命令、快照三个单在途邮箱，以及独立 STOP 和复位同步。配置数据直接由源端提供 | 还缺寄存器持有冻结数据直至握手回收。电机 IRQ 另需接收域同步与唤醒检查 |
| [旧版联合 TB](../sim/tb_bldc_timer_cdc.sv) | CDC 接的是 [通用 timer/PWM 测试封装](../sim/bldc_timer_pwm_harness.sv)，使用 PSC、ARR 和测试控制逻辑 | 这段测试未使用固定 10 kHz 的 Core |
| [当前联合 TB](../sim/tb_bldc_core.sv) 与 [Core](../rtl/bldc_core.sv) | TB 直接驱动 Core。Core 实例化 [u_hall](../rtl/bldc_hall.sv) 和 [u_pwm](../rtl/bldc_pwm_10khz.sv)，自身实现命令、故障、快照和 IRQ | Hall 仅做同步、采样、合法码及序号处理。没有滤波，也没有硬件六步查表 |
| [固定载波 PWM](../rtl/bldc_pwm_10khz.sv) | 计数和帧边界逻辑写在本模块内。子实例是 [compare](../rtl/bldc_pwm.sv) 与三份 [g_bridge[i].dt](../rtl/bldc_deadtime.sv) | [bldc_timer](../rtl/bldc_timer.sv) 留给通用方案。10 kHz 版本无需再串接它 |
| [固件 main.c](../soc/e203/firmware/base/src/main.c) | 仅验证 UART、trap 入口与 CLINT/WFI 唤醒 | 电机寄存器驱动、换相表和中断服务尚待接入 |

## 最先需要对齐的接口

在默认 `DT_W=12` 时，[CDC](../rtl/bldc_cdc.sv) 默认配置宽度为 `110 + DT_W = 122`，而 [Core 定义](../rtl/bldc_defs.svh) 使用 `91 + DT_W = 103`。建议新增集成顶层时显式传入 `.CFG_W(91 + DT_W)`，并按下表生成配置包。旧格式最低位是 PSC，新格式最低位是 K，直接截掉 19 位会错配字段。

| 位段 | 102:95 | 94 | 93:78 | 77:76 | 75:64 | 63:47 | 46:30 | 29:13 | 12:0 |
|---|---|---|---|---|---|---|---|---|---|
| 字段 | Hall 有效掩码 | 续流 | 预留填 0 | 对齐 | 死区 | W | V | U | K |

**建议下一个验证节点**是在双时钟 TB 中用模拟寄存器端连接真实 `bldc_cdc` 和 `bldc_core`。先测配置冻结、换相、快照、STOP、复位与在途事务，再把同一接口交给 ICB 寄存器。板级地址、IRQ 和 IO 仍待确定。

图按[接口表](BLDC_模块接口表.md)、[信号表](BLDC_信号与时钟域表.md)及[固定载波增量](BLDC_Core与Hall联调.md)绘制。板级 E203 路径和外设子树分别展开，最多六层。省略无关分支、寄存器、DFF、gnrl 原语和 PLLA 厂商内部实现。选取的 RTL 路径可在源码中定位，未展开与本图无关的宏分支。本轮只核对文本和图文件，没有重新综合或运行仿真。
