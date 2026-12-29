# BLDC 实验工程

## J-DRIVE-2.1-TUNE · Tang Primer 25K

[工程与构建步骤](soc/e203_bldc_j_drive_2_1_tune/README.md) · [起转调参](soc/e203_bldc_j_drive_2_1_tune/TUNE.md) · [串口命令](soc/e203_bldc_j_drive_2_1_tune/UART.md) · [故障记录](soc/e203_bldc_j_drive_2_1_tune/TRACE.md) · [上板检查](soc/e203_bldc_j_drive_2_1_tune/BENCH.md)

E203 固件执行软启动和 PI 调速，FPGA 负责 Hall 六步换相、PWM、同步 ADC 采样和故障关断。2.1 支持在空闲时通过串口调整起转阶段的 L1、L2，并记录逐拍限流、首次换相与 PI 接管。默认门限为 160 / 240 / 600 个 ADC 码差，L3 固定。复位后恢复默认值。

**本版可驱动六路真实 PWM。** 高云布局布线与离线仿真已通过，本版尚未完成实机起转及闭环调速验收。串口参数范围不代表已标定的电流范围。

| 查找内容 | 文件 |
| --- | --- |
| Board19 | [Gowin 工程](soc/e203_bldc_j_drive_2_1_tune/board19/e203_bldc_drive_2_1_tune.gprj) · [引脚约束](soc/e203_bldc_j_drive_2_1_tune/board19/primer25k.cst) · [时序约束](soc/e203_bldc_j_drive_2_1_tune/board19/primer25k.sdc) |
| 预编译文件 | [SRAM 位流](soc/e203_bldc_j_drive_2_1_tune/verification/gowin/e203_bldc_drive_2_1_tune.fs) · [ITCM 镜像](soc/e203_bldc_j_drive_2_1_tune/firmware/base/build/ram.hex) · [文件校验](soc/e203_bldc_j_drive_2_1_tune/SHA256SUMS) |
| 验证记录 | [时序和引脚](soc/e203_bldc_j_drive_2_1_tune/ACCEPTANCE.md) · [离线仿真](soc/e203_bldc_j_drive_2_1_tune/VERIFICATION.md) · [GTKWave 波形](soc/e203_bldc_j_drive_2_1_tune/WAVES.md) |

使用时只打开 [2.1 目录](soc/e203_bldc_j_drive_2_1_tune/) 里的工程。仓库保留多个版本，请勿递归导入所有 RTL。带 Apache 2.0 声明的文件适用[对应许可](doc/licenses/Apache-2.0.txt)，其他文件保留各自声明。

## 历史版本 · J-DRIVE-1.8-VERIFY · 19 引脚实机验证版

[工程说明](soc/e203_bldc_j_drive_1_8_verify/README.md) · [串口命令与故障码](soc/e203_bldc_j_drive_1_8_verify/UART.md) · [上板检查](soc/e203_bldc_j_drive_1_8_verify/BENCH.md) · [仿真记录](soc/e203_bldc_j_drive_1_8_verify/VERIFICATION.md) · [GTKWave 波形](soc/e203_bldc_j_drive_1_8_verify/WAVES.md)

本版由 E203 固件执行软启动与 PI 调速，FPGA 负责 Hall 六步换相、PWM、同步 ADC 采样和故障关断。**本版会驱动六路实际引脚。** 上电默认关闭输出，满足保护条件后，`START` 可使电机通电。实机起转和闭环调速尚未通过验收。

从仓库根目录进入 1.8 子目录，在 Ubuntu 下校验文件并生成本机 Gowin 配置。

```bash
cd soc/e203_bldc_j_drive_1_8_verify &&
sha256sum --check --quiet SHA256SUMS &&
python3 -B tools/check_cw.py &&
python3 -B tools/configure_gui.py
```

检查通过后，只打开 [1.8 的 Gowin 工程](soc/e203_bldc_j_drive_1_8_verify/board19/e203_bldc_drive_1_8_verify.gprj)。请勿递归导入仓库中的多套同名 RTL。

Git 版移除了 ELF 中含本地路径的调试信息，并更新了校验清单。仿真所需的符号已保留，BIN 和 `ram.hex` 与 1.8 发布包逐字节一致。带 Apache 2.0 声明的源文件适用[对应许可](doc/licenses/Apache-2.0.txt)，其他文件保留各自声明。

## 历史版本 · J 版与 UART 命令

从 [J 版工程](soc/e203_bldc_j_hall_reload/README.md) 开始。这里把本地 Timing4 的 [串口命令解析](soc/e203_bldc_j_hall_reload/doc/uart.md) 接到 `feat/soc-j-hall-reload` 的 `0a0134e`。J 版的 Hall 判断、PWM 重载、S2 急停、时钟与引脚约束保持原样。旧版 `soc/e203_bldc_core125` 独立保留。

- 验证电脑与 E203 的收发选 [5 脚自检](soc/e203_bldc_j_hall_reload/gowin_prj/e203_bldc_soc.gprj)。等待 `BLDC_OK` 后用 115200 8N1 逐行发送 `RPM 1200`、`STATUS`、`STOP`。
- 验证外部 Hall 和 S2 选 [19 脚工程](soc/e203_bldc_j_hall_reload/board19/e203_bldc_soc.gprj)。自检需要指定的外部输入序列，六路功率输出默认高阻。两个工程只打开一个。
- 当前固件只保存目标转速，尚未实现软启动或速度闭环。[H/J 时序报告](soc/e203_bldc_j_hall_reload/doc/performance.md) 使用合并前的镜像。新镜像已做功能仿真，尚未重新布局布线或上板。

## Timing4 · E203 20 MHz 与电机域 100 MHz

完整 SoC 位于 [soc/e203_bldc_core125](soc/e203_bldc_core125/README.md)。从这个目录打开 [Gowin 工程](soc/e203_bldc_core125/gowin_prj/e203_bldc_soc.gprj)。仓库根目录的 `rtl/` 与 `soc/e203/` 保留原有独立基线，递归导入全仓库会引入同名模块。

本次交付用于 Tang Primer 25K 的片内 GPIO 回环和时序对照。板顶仅引出时钟、复位和串口。自检固件按 20 MHz 编译，RTC 为 39062.5 Hz。整机仿真按 115200 8N1 验证串口收发。实板串口、调速命令和功率驱动接口尚未验收。请勿用于驱动电机。

| 内容 | 文件 |
|---|---|
| 系统时钟与约束 | [PLLA](soc/e203_bldc_core125/rtl/boards/primer25k/clk_unit.v) · [SDC](soc/e203_bldc_core125/gowin_prj/primer25k.sdc) |
| CPU 与外设 | [ICB 顶层](soc/e203_bldc_core125/rtl/bldc/bldc_icb.sv) · [寄存器和中断](soc/e203_bldc_core125/doc/registers.md) · [CDC 邮箱](soc/e203_bldc_core125/rtl/bldc/bldc_cdc_mailbox.sv) |
| 电机域 | [Hall 预计算](soc/e203_bldc_core125/rtl/bldc/bldc_hall.sv) · [Core](soc/e203_bldc_core125/rtl/bldc/bldc_core.sv) · [PWM](soc/e203_bldc_core125/rtl/bldc/bldc_pwm_10khz.sv) |
| 验证 | [测试、波形与时序判据](soc/e203_bldc_core125/README.md) · [独立边界测试](soc/e203_bldc_core125/boundary/tb_hall_boundary.sv) |

从仓库根目录开始。Windows 下可将 `python3` 换成 `python`。正常复测使用随包的固定镜像。

```bash
cd soc/e203_bldc_core125
python3 -B run_gowin.py --check
python3 -B sim/run_timing.py --soc
python3 -B tools/check_results.py
python3 -B boundary/run.py .
```

功能验证包含 46 组定向测试、16 组整机及模块回归、20 组独立边界测试。本次更新固件前的 20/100 MHz 布线截图显示 Setup、Hold 违例端点均为 0，最小 Setup 余量 0.045 ns。尚未核对该次虚拟机工程与本提交的逐文件一致性及完整时序报告。

### 2026-12-16 合并版 SoC 历史基线

提交 `d01fe7a` 使用 18/100 MHz，详见[当时的时序分析](doc/BLDC_SoC_CDC瓶颈与成熟方案对比.md)、[验收记录](soc/e203_bldc_core125/doc/acceptance.md)、[独立 Core 测试](integration/core125/README.md)和[双时钟外设基线](integration/periph18_100/README.md)。旧报告和旧版 `diagnostics/compare.py` 请在该提交下复核。

## 先前各阶段的记录

> **公开版说明**  
> 本仓库包含 BLDC 源码、E203 基础工程、仿真、文档及验证记录。首次公开时，移除了实验四历史压缩包、重复的 Ubuntu 结果压缩包和部分可再生成的 Gowin 中间文件。原始备份审计 `tools/check_soc_copy.py` 需要本地实验四压缩包。  
> 已隐去日志中的本机用户名、会话目录标识和虚拟机信息。公开副本按脱敏后的报告字节计算校验值，[对照清单](verification/public_redactions.json)保留了发布前后摘要。RTL、固件、测试和对应源码哈希不变。独立检查使用 `python3 tools/check_project.py`。

2026-12-13 将旧文档包、部分 PWM 截图和握手波形、E203 位流及部分 Gowin 输出移出当前版本。需要复核原件时可查阅[归档清单和获取方式](verification/README.md#历史文件)。

2026-12-13 已完成 [100 MHz 单时钟电机控制子系统](doc/BLDC_Core与Hall联调.md)的独立联调。现有 CDC 与 [E203 CPU 基础工程](soc/e203/README.md)仍分别维护，尚未连接新版 Core。阅读入口有[文档索引](doc/README.md)、[验证证据索引](verification/README.md)和[执行清单](doc/BLDC_基础版执行清单.md)。

## 1. 当前进度

| 部分 | 已有交付和证据 | 尚未覆盖 |
|---|---|---|
| 双输出 PLLA 与 PWM | [独立顶层和复现步骤](doc/BLDC_双输出PLL与PWM.md) · [实跑波形](verification/pll_pwm/waves.html)。50 MHz 输入，18 MHz 与 100 MHz 输出。两套仿真和含 PLLA 的独立布局布线通过 | E203 总顶层、板级 IO、实物失锁和驱动链路 |
| Core、Hall 与固定 10 kHz PWM | 单时钟功能仿真通过。独立夹具 100、110、120 MHz 通过，125 MHz 探索有 52 个建立时间违例 | Hall 抗干扰方案待评审、总线 CDC、实际 PLL、固件、电机板、功率级限值 |
| E203 CPU 基础工程 | 从最终 WFI 上板源码独立复制；原版完整压缩备份；移除实验四显示/按键应用，具体检查见 [CPU 工程](soc/e203/README.md) | 未接入 BLDC 外设、100 MHz 电机域和电机引脚；旧版上板结论不自动继承 |
| CDC | 通信RTL、13类场景×7组配置及负例、源码/展开结构审查 | 完整SoC、物理CDC/MTBF及布局后约束验证 |
| 固定 10 kHz PWM | [RTL 与复现命令](doc/BLDC_100MHz与10kHz_PWM及采样计划.md)，[15 × 15 输入矩阵](doc/BLDC_PWM输入冲突矩阵.md)、清锁、换相和停钟 Break 回归通过。独立夹具 100 MHz 布线后 setup/hold +0.826/+0.228 ns | 板级 PLL、外设集成与实物输出 |
| timer/PWM | 独立RTL、逐拍规格、3个种子共4,114,902拍、5类错误注入 | 真正core的非法配置检查、功率输出完整性 |
| CDC＋timer/PWM | 真实消费者联动，3,010拍检查、7次应用、10次完成（含3次ABORTED） | core仍是测试控制模型 |
| 独立综合 | Gowin：283 Logic、121 FF、BSRAM/DSP均0；估计Fmax 170.831 MHz | 综合估计与实际布线结果分列 |
| 独立布局布线 | 注册边界夹具100 MHz STA通过，setup/hold +1.784/+0.175 ns，0违例 | 完整BLDC/PLL/CDC和板级集成时序另验 |
| Ubuntu实跑 | Ubuntu 22.04.5、Icarus 11.0，完整411万拍/错误注入/CDC联动与回归通过 | 首次可选Tcl检查缺依赖，补齐后单独重跑通过，失败记录保留 |

快速检查覆盖 18 份汇总，含双输出 PLLA 与 PWM、PWM 输入冲突、Core 功能、100 MHz 与 120 MHz 时序。110 MHz 和 125 MHz 的探索记录单独保留。

## 2. 目录与文件职责

```text
exp/BLDC/
├─ README.md                     本入口：进度、目录、命令、维护规则
├─ doc/                          任务书/原理图、总体设计、模块规格和文字报告
│  └─ README.md                  阅读顺序和规格优先关系
├─ archive/                      实验四 WFI 原始压缩备份及逐文件哈希
├─ soc/e203/                     独立维护的 CPU 基础工程、固件、板级工程和检查
├─ rtl/                          自设计电机模块 RTL
│  ├─ primer25k/                 双输出 PLLA、复位与独立 PWM 顶层
│  ├─ bldc_core.sv               电机域命令、故障、快照及换相管理
│  ├─ bldc_hall.sv               Hall 同步、合法码检查及序号，无滤波
│  ├─ bldc_defs.svh              固定 10 kHz 命令与结果码
│  ├─ bldc_cdc.sv                CDC通道顶层
│  ├─ bldc_cdc_mailbox.sv        单在途邮箱
│  ├─ bldc_cdc_sync.sv           电平/复位同步器
│  ├─ bldc_timer.sv              共享计数、分频、更新时隙/周期事件
│  ├─ bldc_pwm.sv                三相比较及动作请求选择
│  ├─ bldc_pwm_10khz.sv          固定载波顶层、分数使能、帧提交与关断
│  └─ bldc_deadtime.sv           单桥臂死区，顶层实例化三次
├─ sim/                          TB、测试连接顶层和运行脚本
│  ├─ build_cdc/                 可再生编译产物，忽略提交
│  └─ build_timer/               可再生编译产物/错误注入副本，忽略提交
├─ syn/                          独立综合、布局布线夹具/约束及STA自动检查
├─ constraints/                  CDC约束模板和接入说明
├─ verification/                 验证汇总、原始证据和历史归档索引
│  ├─ README.md                  汇总、日志、失败记录和适用范围
│  ├─ cdc/                      CDC报告
│  └─ timer/                    独立回归和CDC局部联动
│     ├─ synthesis/             Gowin原始综合报告及首次失败记录
│     └─ pnr/                   实际布局布线STA、SDF及自动判定
└─ tools/
   └─ check_project.py          快速核对文件/文档链接/已有报告的源码哈希
```

`sim/bldc_timer_pwm_harness.sv`只是连线测试顶层，同时供综合使用，不是正式SoC或core。`syn/timer.sdc`是独立timer的10 ns时钟意图；`constraints/bldc_cdc_constraints.tcl`是跨域模板，两者用途不同。现有源码、测试和报告路径保持稳定。

## 3. 编译与检查入口

以下命令在仓库根目录执行。Ubuntu 用 `python3`，Windows 用 `python`。仿真需要Icarus的`iverilog/vvp`，已有工具不必重复安装。

```bash
# 只核验目录、链接和已有证据是否匹配当前源码，不跑仿真
python3 tools/check_project.py

# 只需 Icarus 的双输出 PLLA 故障注入和 PWM 自检
python3 sim/run_pll_pwm.py

# 只需 Icarus 的 PWM 输入矩阵、异步关断及独立波形测试
python3 sim/run_pwm_conflicts.py
python3 sim/run_pwm_checks.py

# 先复核与当前 RTL 对应的 100/120 MHz 布线报告，再运行六组独立仿真
python3 sim/run_core_checks.py

# CDC回归及源码/展开检查，通常秒级；第二步依赖第一步生成的vvp
python3 sim/run_cdc_checks.py
python3 sim/check_cdc_structure.py

# timer/PWM完整回归＋CDC局部联动，已有Windows记录约9.5分钟
bash sim/run_timer_checks.sh
# Windows分别运行：
# python sim/run_timer_checks.py
# python sim/run_timer_cdc_checks.py
```

可选CDC约束模板语法检查：`python3 sim/check_cdc_constraints.py`，需要tkinter（Ubuntu为`python3-tk`）。它不执行真实网表STA。独立Gowin综合入口：

```bash
python3 syn/run_timer_synth.py --gw-sh /path/to/Gowin/IDE/bin/gw_sh
```

综合脚本在ASCII临时目录运行，报告回存`verification/timer/synthesis/`。注册边界夹具布局布线与自动STA入口：

```bash
python3 syn/run_timer_pnr.py --gw-sh /path/to/Gowin/IDE/bin/gw_sh
python3 syn/test_timing_checker.py
# 在实际Ubuntu环境运行，记录系统/工具版本和全部回归结果
python3 sim/run_ubuntu_validation.py
```

布线报告在`verification/timer/pnr/`，夹具含额外143个源/目的及观测FF，总资源418 Logic、264 FF。结论限定独立顶层和交付约束，不代表完整板级工程通过。

Ubuntu原始日志与版本单独保存在`verification/ubuntu/`；最终结果读[completion.json](verification/ubuntu/completion.json)。`first_attempt.json`保留首次缺少python3-tk的失败，成功RTL结果经哈希复核复用，只补跑失败的Tcl检查。新环境先安装`python3 iverilog python3-tk`再运行Ubuntu入口。临时SSH公钥已移除并验证不能登录，见[清理记录](verification/ubuntu/access_cleanup.json)。

## 4. 后续维护约定

- 新RTL放`rtl/`，TB/测试辅助模块和回归脚本放`sim/`；规格放`doc/`，原始证据放`verification/<模块>/`。
- 复用的 E203 SoC 单独维护在 `soc/e203/`，它有自己的 `rtl/firmware/sim/gowin_prj` 和检查记录。新增电机模块仍只维护在顶层 `rtl/`；集成时统一引用，避免复制出两份电机 RTL。`archive/` 是不可覆盖的历史备份，不用于日常编译。
- 编译副本和注入错误的RTL只放`build_*`；正式源文件只维护一份。`.gitignore`排除build目录及Python缓存。
- 保留汇总、校验所需的原件和有意义的失败记录。已归档的生成文件由 `.gitignore` 按路径排除。变更证据位置时同步更新索引和文档链接。
- 修改源码后用`tools/check_project.py`检测证据是否过期；哈希不符时重跑受影响验证，不手动修改旧summary的哈希来“恢复PASS”。
- 运行器会覆盖对应报告目录。要保留一个交付版本，应先将源码与报告一起归档或提交版本控制，再跑新版本。
- 新对话先读本README、文档索引及当前模块规格。整体取舍、已实现模块和未完成任务分开记录，避免把独立模块PASS误当成整机完成。
