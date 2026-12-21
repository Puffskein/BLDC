# E203 搭载合并版 Core 的验证记录

> 下文对应 `d01fe7a` 的 18 MHz 历史基线。当前工程使用 20 MHz，见 [Timing4 说明](../README.md)。

2026 年 12 月 16 日。目标为 Tang Primer 25K，器件 GW5A-LV25MG121NC1/I0。采用 Gowin Education 1.9.11.03，板上输入 50 MHz，CPU 与总线 18 MHz，电机域 100 MHz。独立 Core 的 125 MHz 测试使用寄存器包围的测试顶层，本次接入完整 E203 且维持原 PLL。板顶有四个外部引脚，Hall、Break 和六路逻辑输出在片内回环。

## 功能通过

Windows 上运行 Icarus 和 vvp，CPU 从 ITCM 中的原 4308 字节固件启动。未重新编译固件，镜像和输入文件校验通过。上版与本次 16 份仿真日志、8 份编译日志的内容哈希全部相同。额外的邮箱观测单独执行。

|范围|通过情况|
|---|---|
|时钟、复位、WFI、CLINT|3 组。PLL 为理想模型，覆盖锁定等待、失锁和唤醒|
|寄存器、双时钟外设和复位恢复|11 组。包含 103 位配置逐位检查、五种时钟相位和每个相位的 13 类复位情形|
|O13 和 PLIC|1 组。101 笔请求，100 笔响应，1 笔复位撤销|
|完整 E203 CPU|1 组。233 笔 O13 全部应答。8 次机器外部中断，PLIC 40 领取和完成各 8 次。串口输出 BLDC_OK 后进入 WFI|

CPU 测试记录了 3 次帧结束，帧间隔 10,000 个电机时钟，即 100 µs。7 次有效 SET_PHASE 包括初次选相和 6 次 Hall 更新，观察到六种导通组合。Hall 确认到相位命令接受最长 1,009 拍，即 10.09 µs。片内 Break 触发后清空导通请求并锁存原因。上述延迟只代表本程序和仿真激励。

[回归汇总](../verification/soc/summary.json) · [CPU 日志](../verification/soc/tb_soc_bldc.log) · [片内回环及接口](integration.md)

## 观察邮箱等待窗口

[观测器](../diagnostics/tb_mailbox.sv) 只读监视原 CPU 程序。数据发布时间取源端 valid 拉起时刻，请求时间取发送域 valid 与 ready 握手沿，接收时间取目的域握手沿。返回计时从目的域 done 拉起至总线 WAIT_ACK 采样结果。所有数字都是理想时钟 RTL 仿真中的最小观测值。

|通道|事务数|发布至接收|请求至接收|结果发布至总线采样|
|---|---:|---:|---:|---:|
|配置 103 位|1|85.402 ns|29.846 ns|172.378 ns|
|命令 35 位|21|76.554 ns|20.998 ns|136.914 ns|
|快照 82 位返回|10|仅请求|20.234 ns|136.714 ns|

三条通道都完成握手及回零，未检测到等待期间载荷变化或返回值不一致。快照正向只传请求，测试模块的固定占位位没有业务含义。结果不能当成物理最小建立余量。它没有覆盖硬件亚稳态、所有相位和复位时序，也不允许直接使用这些观测值设置多周期约束。

[观测结果](../verification/mailbox/summary.json) · [逐笔日志](../verification/mailbox/mailbox.log)

## 布局布线未通过

主实验与上版采用相同的 `place_option 1`、`route_option 1`。对照实验只去掉这两项覆盖，采用工具默认值。三个工程的时钟、板级引脚、镜像、SDC 和综合顶层一致。四条时钟约束和两条原有外部引脚例外均处于激活状态。没有新增跨时钟域假路径。仅替换四个 RTL 文件，完整源文件清单和验证方式见[集成说明](integration.md)。

|指标|上版整机|本版主实验|本版默认布局布线|
|---|---:|---:|---:|
|系统域 Fmax，目标 18 MHz|26.885|24.634|21.838|
|电机域 Fmax，目标 100 MHz|84.909|92.845|91.706|
|全芯片 Setup / Hold 违例端点|544 / 0|550 / 0|554 / 0|
|motor100 的 Setup 汇总端点数|207|112|130|
|motor100 的 Setup 总负余量，ns|−157.649|−57.923|−48.499|
|最差 Setup / Hold，ns|−12.583 / +0.275|−9.826 / +0.273|−9.890 / +0.273|
|最差 Recovery / Removal，ns|−2.833 / +0.308|−2.801 / +0.287|−3.440 / +0.293|
|Logic / Register|10828 / 5286|11277 / 5300|11277 / 5300|
|BSRAM / 外部 IO|18 / 4|18 / 4|18 / 4|

同设置下，电机域报告频率增加 7.936 MHz，最差建立余量改善 2.757 ns，整机 Logic 增加 449、寄存器增加 14。报告的全芯片违例端点数与单个时钟的总负余量表统计范围有别，不能用两者相减推算所有 CDC 违例。主实验最差余量和电机域 Fmax 优于默认组，默认组的 motor100 总负余量绝对值较小。两组均无法签核。主实验与上版的综合告警类别和各类别数量一致，未发现定位到 rtl/bldc 的综合告警。

### 先定位哪几条路径

1. **配置跨域。** 主实验最慢路径从 `u_regs/cfg_data_o_76_s0/Q` 到 `u_core/u_pwm/g_frozen.limits_q_s0/D`。第 76 位属于对齐模式。数据延迟 10.797 ns，当前分析按 sys18 至 motor100 的 1.111 ns 边沿关系检查，建立余量 −9.826 ns。默认组最差路径换成第 77 位。配置与命令由邮箱冻结，控制握手经过同步器，载荷直达 Core。预查寄存器每拍采样，只有合法握手后的结果才应被消费。建议在电机域先锁存已稳定的载荷，再由本地寄存器驱动范围校验与命令译码。要重新核对握手等待拍、STOP 取消、同拍故障与完成顺序，并为实际载荷端点审查最大和最小延迟。
2. **GPIO3 的 Break 回环。** 主实验 Setup 报告展示的前 25 条全部为 sys18 至 motor100，其中另外 24 条从 GPIO 的 `xorReg_3` 发出，进入 IRQ、PWM 等路径。这个样本不能代表全部 550 个违例。应保留立即禁止输出，复核异步置位、同步释放及电机域内部状态判定的分工，避免直接让异步输入驱动大量普通寄存器使能。不可用给整条 Break 加两拍延迟的方法解决。
3. **复位恢复。** 最差恢复路径从 `u_soc/reset_count_11_s1/Q` 到 `u_cdc/u_motor_reset/release_meta_q_s0/CLEAR`。逐级检查真正的异步复位端点、释放同步器和后续扇出。保留同步器级间时序检查，不能笼统屏蔽两域。
4. **电机域内部。** 布线后 motor100 报告 Fmax 仍低于目标。导出电机域到电机域的独立路径清单后再决定是否继续拆分比较或控制逻辑。不可直接将 550 个端点全部解释成 CDC 误报。

### 查阅证据

- [三组对比及每组前 25 条建立路径](../verification/comparison.json)
- [主实验时序复核](../verification/fpga/timing_review.json) · [原始布局布线时序](../verification/fpga/impl/pnr/e203_bldc_soc_tr_content.html) · [资源](../verification/fpga/impl/pnr/e203_bldc_soc.rpt.txt) · [引脚](../verification/fpga/impl/pnr/e203_bldc_soc.pin.html)
- [上版时序](../verification/previous/timing_review.json) · [默认选项时序](../verification/default_options/timing_review.json) · [默认选项 Tcl](../verification/default_options/build_primer25k.tcl)
- [项目 SDC](../gowin_prj/primer25k.sdc) · [尚未映射到整机的 CDC 模板](../constraints/bldc_cdc_constraints.tcl)

本轮没有修改外设协议、信号极性、固件、板级 PLL 或约束，没有下载到 FPGA，也未接入功率驱动。复核命令和目录说明见 [README](../README.md)。
