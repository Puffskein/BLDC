# 完整 SoC 的接线与自检原理

> 下文对应 `d01fe7a` 的 18 MHz 历史基线。当前工程使用 20 MHz，见 [Timing4 说明](../README.md)。

## 源码来源

从独立的 E203 CPU 工程与第 5 阶段验收的仿真副本构建。保留 SoC 各级真实接线，Gowin 工程与仿真从同一份 gprj 读入设计源码。BLDC 子目录包含 12 个 SystemVerilog 设计文件和一个定义头文件。所有设计文件均在本目录内，仿真阶段不生成、不改写 RTL。

[来源校验表](inputs.json) 保存原 CPU、第 5 阶段以及本轮独立 Core 的文件哈希。第 5 阶段有 157 个输入，本版保留 152 个，改变了板顶和四个电机域文件。与紧邻的上一版完整 SoC 相比，仅四个电机域 RTL 发生变化。清单共 156 个设计源和仿真的 timescale.v，头文件另由 include 引入。仿真模型与测试台不进入实际 FPGA 设计清单。

### 本版集成范围

|源文件|修改及影响|
|---|---|
|[bldc_core.sv](../rtl/bldc/bldc_core.sv)|提前装载换相截止计数，单独生成桥臂撤销请求，外层配置和命令接口不变|
|[bldc_pwm_10khz.sv](../rtl/bldc/bldc_pwm_10khz.sv)|用偏移余数的符号位判断步进，提前判断配置范围。在 Core 中启用 FROZEN_CFG 和 LEG_CANCEL|
|[bldc_hall.sv](../rtl/bldc/bldc_hall.sv)|保存前一拍的样本数量判定，在原确认拍发布有效性|
|[bldc_deadtime.sv](../rtl/bldc/bldc_deadtime.sv)|优先撤销目标和导通，计数值只在当前目标有效时有意义。新请求重新装载完整死区|

本版沿用原 CPU 和电机时钟、固件、总线、CDC 邮箱、PLIC 及引脚。优化版和 `integration/core125/rtl` 的 8 个文件逐字节相同。125 MHz 是独立寄存器测试顶层的压力条件。完整系统以 18 MHz 和 100 MHz 布局布线。

```text
e203_primer25k_top                   clk50、reset_btn、uart_rx、uart_tx
└─ e203_soc_demo
   ├─ clk_unit                       PLLA 输出 18 MHz 和 100 MHz
   └─ e203_soc_top
      └─ e203_subsys_top
         └─ e203_subsys_main
            ├─ e203_cpu_top          E203、ITCM、DTCM
            ├─ e203_subsys_plic      pwm0_irq_0  →  输入下标 39  →  ID 40
            └─ e203_subsys_perips    18 MHz PPI / O13
               └─ bldc_icb           0x1004_0000 至 0x1004_0FFF
                  ├─ bldc_regs       ID = 0x424C4402
                  ├─ bldc_cdc        三个邮箱、STOP、双方重连
                  ├─ bldc_core       PWM、Hall、测速、IRQ、换相与故障
                  └─ u_irq_cdc       单独的两级电平同步
```

### 八个关键 RTL 文件

|文件|相对 CPU 基线的改动|
|---|---|
|[clk_unit.v](../rtl/boards/primer25k/clk_unit.v)|PLLA 新增 CLKOUT1，保留系统时钟、锁定等待和 RTC|
|[e203_primer25k_top.v](../rtl/boards/primer25k/e203_primer25k_top.v)|板内数字回环，只保留 4 个原有物理 IO|
|[e203_soc_demo.v](../rtl/core/e203_soc_demo.v)|引出电机时钟，结合锁定与系统复位产生 safe_async_ni|
|[e203_soc_top.v](../rtl/core/e203_soc_top.v)|传递时钟、许可、Hall、Break、输出请求|
|[e203_subsys_top.v](../rtl/core/e203_subsys_top.v)|继续向子系统传递信号|
|[e203_subsys_main.v](../rtl/core/e203_subsys_main.v)|将外设与原 PLIC 输入相连|
|[e203_subsys_perips.v](../rtl/core/e203_subsys_perips.v)|将 O13 的错误响应替换成实际 ICB 从机，绑定未启用外设 IRQ|
|[sirv_plic_man.v](../rtl/core/sirv_plic_man.v)|在 claim 握手时使用本次 rsp_rdata，避免误用上一次响应|

## 回环的物理边界

|信号|当前连接|
|---|---|
|GPIO 输出 [2:0]|片内模拟 Hall[2:0]，100 MHz 同步与整码滤波|
|GPIO 输出 [3]|片内模拟高有效 Break，异步禁止驱动并锁存原因|
|GPIO 输入 [13:11]、[10:8]|三路高侧、三路低侧的内部逻辑请求，经 GPIO 自身输入同步，仅供诊断|
|GPIO 16、17|板载 UART RX 与 TX，115200 8N1|
|芯片外部|clk50/E2、reset_btn/H11、uart_rx/B3、uart_tx/C3|

读 GPIO 的六位状态只用于观察稳定的导通组合。独立同步后的多位值可能来自不同采样沿，正式控制使用 82 位原子快照。模拟 Break 不能代替独立急停。尚未确定驱动板端口、HIN/LIN 极性、外部急停输入、最小死区和实机 Hall 顺序。三拍死区仅为仿真测试值。

## CPU 做了什么

1. ITCM 由 ram.hex 初始化，C 程序显式设置 mtvec，关闭定时器干扰，初始化 GPIO、UART 和 PLIC。使用 32 位对齐操作访问 PLIC 使能寄存器 0x0C002004 的 bit 8。
2. 读 BLDC ID 与链路状态，清上电互锁，提交 K=3750、三路 CCR=3750、左对齐、Hall 连续 4 拍稳定、许可掩码 0x7E，核对完成序号与应用序号。载波 10 kHz，等效计数率 75 MHz，原始占空比 50%。
3. 从首份快照读取 Hall 001，预选第一组动作后 START。首个真实完整 PWM 帧触发中断，ISR 再屏蔽周期中断，保留 Hall 和 Break。屏蔽后周期 pending 仍可锁存，因此部分 Hall 快照中能读到 0x03。
4. 程序按下表产生一次合成六步序列。每个 Hall 更新触发独立中断，ISR 读快照、核对序号、查表、发 SET_PHASE、清事件、等待 IRQ 撤销并完成 PLIC 40。每次主循环等到对应逻辑组合出现才推进。测试台另行检查每个导通相及上下桥臂互斥。
5. 置内部 Break，核对故障保持，清中断并 STOP。最后只在满足全部条件时发出 BLDC_OK 并执行 WFI。错误时发出 FAIL 和两位十六进制错误码。

|模拟 Hall|高侧 PWM|低侧回流|关闭|动作编码|
|---|---|---|---|---|
|001|U|V|W|0x0D|
|011|U|W|V|0x31|
|010|V|W|U|0x34|
|110|V|U|W|0x07|
|100|W|U|V|0x13|
|101|W|V|U|0x1C|

这是用于片内自检的相序。CPU 主动产生每次 Hall 变化，测试不反映最坏 ISR 延迟、真实转速或异步噪声。速度反馈为相邻合法边沿间隔，未加入 RPM 闭环。正式硬件需要重新设计板顶输入输出、独立急停与驱动许可，再验证 CDC 和时序。
