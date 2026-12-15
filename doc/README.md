# BLDC 文档索引

更新于 2026-12-15。先看[项目总览](../README.md)确认当前进度，再按本表定位。

| 阅读内容 | 文件 | 用途 |
|---|---|---|
| 原始要求 | [课程任务书](2026-02.bldc_drv_实验要求.pdf)、[功率板原理图](<BLDC for 25k功率驱动板原理图.pdf>) | 评分要求、硬件连接依据 |
| 25K 主系统与 Hall 反馈 | [模块与源码](main_hall/README.md)、[SoC 接入](main_hall/SoC.md)、[寄存器与接口](main_hall/寄存器与接口.md)、[PLIC](main_hall/PLIC.md) | 对照 E203 仿真副本、ICB 配置与快照、Hall 采集和中断处理 |
| 主系统与 Hall 验证 | [波形教程](../sim/main_hall/wave_lab/README.md)、[回归与波形索引](../verification/README.md#主系统与-hall-反馈)、[验收与记录](main_hall/验收与记录.md) | 复现仿真、检查结果、记录 AI 辅助范围与本人复核 |
| 10 kHz 载波与采样规划 | [100 MHz 与 10 kHz PWM 及采样计划](BLDC_100MHz与10kHz_PWM及采样计划.md)、[25K 核心板图](Tang_Primer_25K_52300_Schematic.pdf)、[Dock 图](Tang_Primer_25K_Dock_60033_Schematic.pdf) | 当前载波、波形、死区、Hall、电流 ADC、Break 及计数器预留 |
| 其他载波算例 | [19 kHz 原有参数与波形](BLDC_100MHz与19kHz_PWM实施计划.md) | 历史配置及独立测试记录 |
| 总体取舍 | [方案与取舍表](BLDC_方案与取舍表.md) | 三份参数、无FIFO、提交序号、48位快照、固件换相等决定 |
| 模块边界 | [模块接口表](BLDC_模块接口表.md) | D/T决策编号、端口和数据所有权；含后续增量 |
| 信号连接 | [信号与时钟域表](BLDC_信号与时钟域表.md) | 时钟域、连接、CDC及优先级 |
| 进度 | [基础版执行清单](BLDC_基础版执行清单.md) | 已完成项目和剩余验收 |
| CDC模块 | [CDC协议与验证](BLDC_CDC协议与验证.md) | V0.4冻结保持、复位恢复、独立测试边界 |
| timer/PWM规格 | [timer逐拍规格](BLDC_timer逐拍规格.md) | V0.5计数、比较、启动、ARR=0、更新和STOP同拍行为 |
| timer/PWM证据说明 | [timer测试报告](BLDC_timer测试报告.md) | 定向/随机测试、五类错误注入、局部联动及综合解释 |
| 原始证据 | [验证证据索引](../verification/README.md) | 机器汇总、日志和Gowin原始报告 |
| E203 CPU 基础工程 | [整理说明](E203_CPU基础工程整理说明.md)、[编译入口](../soc/e203/README.md)、[原版备份](../archive/README.md) | 复用实验四已验证 SoC；新版本的检查与旧版上板记录分开 |

## 版本与规格关系

- V0.3是整体方案，不表示所有模块已经实现。
- V0.4落实CDC通信契约；复位任一侧会清空整个BLDC相关通信/所有者状态，需重新初始化。
- V0.5落实timer/PWM逐拍行为，继续使用V0.4 CDC契约。**ARR=0已定义为单步退化周期**，取代早期“建议ARR>=1”；PWM新增run/stop输入，不能继续按旧接口实例化。
- timer/PWM的逐拍行为以V0.5专用规格为准；若公共接口表和专用规格出现冲突，应核对后同步修正文档，不默默选择一个版本编码。

`BLDC_timer逐拍规格.md`已经纳入测试报告的SHA-256。修改它会使旧证据不再匹配，即使只是文档编辑，也需要说明变化并重新建立对应证据。

## 验证范围与待办

[固定 10 kHz 载波模块](BLDC_100MHz与10kHz_PWM及采样计划.md)独立验证了三桥臂死区、Break 关断与六路逻辑导通输出。主系统仿真复用通用 timer、PWM、死区和 CDC 模块，增加 ICB 寄存器、Hall 反馈、故障及中断管理。接口位定义以[本次寄存器说明](main_hall/寄存器与接口.md)为准。E203 基础工程保留原状，仿真由脚本生成接入外设的副本。

2026-12-11 已补充注册边界 timer/PWM 夹具的 100 MHz 布局布线 STA（setup/hold 无违例）和 Ubuntu 22.04.5 原生 Icarus 11.0 的回归记录。Ubuntu 首次缺 Tk 和补跑记录分别保留。完整系统的时钟、物理 CDC、布局布线、引脚、换相表和实际转速仍需单独验证。
