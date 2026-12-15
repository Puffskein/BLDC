# Primer 25K 主系统与 Hall 外设接入

原 25K 工程已将 50 MHz 板载时钟接到 PLLA，向 E203 和 ICB 提供 18 MHz。PPI 已对 `0x1004_0000` 做了 4 KiB 译码，但原来 O13 只返回访问错误。生成版保留这套 CPU 和总线，增加 100 MHz 电机时钟、BLDC 从设备和中断通路。板顶逻辑输出锁闭，未分配功率板引脚。

## 复现

在 BLDC 项目根目录运行下列 PowerShell 命令。需要 Python 3、Icarus Verilog 和 vvp。每次使用新目录，原 `soc/e203`、`rtl` 和 Gowin 工程保持不变。

```powershell
$out = Join-Path $env:TEMP ("bldc_soc_" + [guid]::NewGuid().ToString("N"))
python -B tools/main_hall/prepare_soc.py --project (Get-Location).Path --out $out --check
```

[prepare_soc.py](../../tools/main_hall/prepare_soc.py) 从 `soc/e203/gowin_prj/e203_primer25k.gprj` 读取已启用的 Verilog 源文件，从[顶层 rtl](../../rtl) 读取电机模块，复制到仿真副本的 rtl/bldc/。仅需生成副本时可省略 `--check`。脚本按当前工程版本检查模块、实例和替换位置，遇到不匹配的源码会报告错误。请修改原始输入或适配脚本后重新生成，避免直接维护临时副本。

[逐文件差异](../../verification/main_hall/regression/soc_changes) 记录了板顶、时钟、总线、中断和约束的变化。可与 [E203 基础工程](../../soc/e203) 对照阅读。仿真脚本直接根据原始工程生成新的接线。

## 从板顶到寄存器

下表路径相对于生成目录。按模块名和实例名可在源码中沿这条连接查找。

| 模块 / 实例 | 文件 | 本次工作 |
|---|---|---|
| `e203_primer25k_top` | `rtl/boards/primer25k/e203_primer25k_top.v` | 保留时钟、复位、UART，增加逻辑 Hall、break 输入和两组三相请求输出。最后一级将六路输出锁为逻辑零。 |
| `e203_soc_demo / u_soc` | `rtl/core/e203_soc_demo.v` | 取得双路时钟，将锁定资格与系统复位形成的禁止信号送往下层。 |
| `clk_unit / clk_unit` | `rtl/boards/primer25k/clk_unit.v` | 在 `u_soc` 内生成 18 MHz、100 MHz 和原 RTC 时钟。 |
| `e203_soc_top / e203_soc_ins` | `rtl/core/e203_soc_top.v` | 传递逻辑端口、电机时钟及安全禁止信号。 |
| `e203_subsys_top / u_e203_subsys_top` | `rtl/core/e203_subsys_top.v` | 传递到主子系统。 |
| `e203_subsys_main / u_e203_subsys_main` | `rtl/core/e203_subsys_main.v` | 复用 E203 的 PPI、外设复位和通向 PLIC 的 IRQ 线。 |
| `e203_subsys_perips / u_e203_subsys_perips` | `rtl/core/e203_subsys_perips.v` | 在 O13 端替换旧错误应答器，分别同步释放两域复位。 |
| `bldc_icb / u_bldc` | [bldc_icb.sv](../../rtl/bldc_icb.sv) | 总线侧接 [寄存器](../../rtl/bldc_regs.sv)，通过原 CDC 与 [电机域](../../rtl/bldc_core.sv) 交换配置、指令、快照。 |

### 地址与中断

CPU 读写经 BIU → PPI → `sirv_icb1to16_bus` → O13 → `u_bldc`。区间是 `0x1004_0000–0x1004_0FFF`。旧线名 `expl_axi_icb_*` 沿用，传输协议为 ICB。命令包含读写、32 位地址、32 位写数据、4 位字节掩码和 valid/ready，应答含读数据、错误位和 valid/ready。

电机域将屏蔽后的中断请求锁存为电平，经同步进入总线时钟域，再由 `pwm0_irq_0` 接入 `e203_subsys_plic.v` 的 `plic_irq_i_39`。因 `sirv_plic_top.v` 在向量最低位插入了保留的 0 号源，软件使用 **PLIC ID 40**。已裁剪的 QSPI、UART1、其他 PWM 和 I²C 悬空中断线在生成版置零，保留 UART0、GPIO 等现有连接。

[fix_plic.py](../../tools/main_hall/fix_plic.py) 修正生成副本中 `sirv_plic_man.v` 的 claim ID 比较。读请求被接受时要比较本次待锁存的数据，使用上次的应答值可能导致本次中断没有正确取走。软件仍需先清电机外设事件，再向 PLIC 写回完成 ID。详见 [PLIC 寄存器与固件入口](PLIC.md)。

### 时钟与复位

| 信号 | 参数与用途 |
|---|---|
| `clk50` | 50 MHz 参考输入。沿用 `IDIV=1`、`FBDIV=1`、`MDIV=18`，VCO 目标 900 MHz。 |
| `CLKOUT0` | 除以 50 得 18 MHz，供 E203、ICB 和 PLIC。RTC 再除以 512，约 35.156 kHz。 |
| `CLKOUT1` | 启用第二路并设置 `ODIV1_SEL=9`，目标 100 MHz。Hall、测速和定时器共用此时钟。 |

PLLA 静态参数对应 [高云 UG306 第 5.2 节](https://cdn.gowinsemi.com.cn/UG306.pdf)。生成目录中的 `gowin_prj/primer25k.sdc` 补入 `motor100` 时钟描述，未增加跨域路径豁免。外部复位或丢锁会撤销时钟资格。原逻辑使用 50 MHz 参考计满 100000 拍，再经 18 MHz 同步释放和 2048 拍延时让 RTC 域完成初始化。外设把时钟资格、系统复位、总线复位与外设复位合并，异步拉低两域复位，各域再通过自己的两级同步器释放。

## 验证范围

`--check` 使用输出目录内的相对路径运行下列检查。当前版本三项均通过。

| 检查 | 验证内容 |
|---|---|
| 完整顶层展开 | 按 `sources.f` 加载真实 E203 与外围 RTL，顶层为 `e203_primer25k_top`。 |
| `sim/primer25k/tb_clock.sv` | 在理想时钟模型下核对 PLLA 配置、18/100 MHz 周期、至少 2 ms 锁定资格、RTC 除频、丢锁和外部复位。 |
| `sim/tb_bldc_o13.sv` | 从真实 PPI 入口读 ID `0x424C4401`、检查背压、TIMING 回读及部分字节写、零掩码、未对齐与越界偏移报错、复位取消读应答、UART 与 GPIO 回归。共接收 15 笔，返回 14 笔，另 1 笔由复位取消。 |

`sources.f` 含仿真预定义，PLLA 理想模型 `sim/primer25k/plla_test_model.v` 只在仿真时额外传入。上述检查不执行 CPU 固件，固件联调由 [run_e203.py](../../sim/main_hall/run_e203.py) 单独运行 [tb_e203_hall.sv](../../sim/main_hall/tb_e203_hall.sv)。未执行 Gowin 综合、布局布线或板测，双输出 PLL 的实际占空比、脉宽与时序仍需厂商工具核验。

`hall_async_i[2:0]` 和 `break_async_i` 是逻辑接口，后者约定进入 RTL 时已规范为高有效。六路输出有板顶常量阻断，外设也保持默认 `SIM_RUN=0`。逻辑零不代表已核实的驱动板关断电平。生成目录不提供新增引脚约束、相序接线或可下载的位流。
