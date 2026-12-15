# BLDC 实验工程

> **公开版说明**  
> 本仓库包含 BLDC 源码、E203 基础工程、仿真、文档及验证记录。首次公开时，移除了实验四历史压缩包、重复的 Ubuntu 结果压缩包和部分可再生成的 Gowin 中间文件。原始备份审计 `tools/check_soc_copy.py` 需要本地实验四压缩包。  
> 已隐去日志中的本机用户名、会话目录标识和虚拟机信息。公开副本按脱敏后的报告字节计算校验值，[对照清单](verification/public_redactions.json)保留了发布前后摘要。RTL、固件、测试和对应源码哈希不变。独立检查使用 `python3 tools/check_project.py`。

2026-12-13 将旧文档包、部分 PWM 截图和握手波形、E203 位流及部分 Gowin 输出移出当前版本。需要复核原件时可查阅[归档清单和获取方式](verification/README.md#历史文件)。

**[25K 主系统与 Hall 反馈](doc/main_hall/README.md)** 在仿真副本中将 BLDC 外设接到 E203，验证 CPU 经 ICB 写配置、读状态、响应中断和 Hall 相位采集与测速。可查看[波形教程](sim/main_hall/wave_lab/README.md)和[测试结果](verification/README.md#主系统与-hall-反馈)。联合仿真期间功率输出关闭，板级联调和实机转速仍待验证。

原有 V0.3 总体方案、V0.4 独立 CDC、V0.5 独立 timer/PWM 及 [E203 CPU 基础工程](soc/e203/README.md) 分别保留。直接打开 `soc/e203/` 的 Gowin 工程仍是 CPU 基础版。其他入口包括[文档索引](doc/README.md)、[验证证据索引](verification/README.md)、[执行清单](doc/BLDC_基础版执行清单.md)。

## 1. 当前进度

| 部分 | 已有交付和证据 | 尚未覆盖 |
|---|---|---|
| 主系统与 Hall 联合仿真 | [回归记录](verification/main_hall/regression/summary.txt)和[波形测试](verification/main_hall/waves/summary.txt)覆盖 ICB、跨域提交与读回、PLIC 源 40、中断返回、Hall 滤波与间隔测速 | 集成后的布局布线、物理 CDC、板级接口和真实电机验证 |
| E203 CPU 基础工程 | 从最终 WFI 上板源码独立复制；原版完整压缩备份；移除实验四显示/按键应用，具体检查见 [CPU 工程](soc/e203/README.md) | 未接入 BLDC 外设、100 MHz 电机域和电机引脚；旧版上板结论不自动继承 |
| CDC | 通信RTL、13类场景×7组配置及负例、源码/展开结构审查 | 完整SoC、物理CDC/MTBF及布局后约束验证 |
| 固定 10 kHz PWM | [RTL 与复现命令](doc/BLDC_100MHz与10kHz_PWM及采样计划.md)，六路死区后边沿、配置与 START 同拍、运行中配置切换及停钟 Break 仿真通过。独立夹具 100 MHz 布线后 setup/hold +0.388/+0.178 ns | 板级 PLL、外设集成与实物输出 |
| timer/PWM | 独立RTL、逐拍规格、3个种子共4,114,902拍、5类错误注入 | 真正core的非法配置检查、功率输出完整性 |
| CDC＋timer/PWM | 真实消费者联动，3,010拍检查、7次应用、10次完成（含3次ABORTED） | core仍是测试控制模型 |
| 独立综合 | Gowin：283 Logic、121 FF、BSRAM/DSP均0；估计Fmax 170.831 MHz | 综合估计与实际布线结果分列 |
| 独立布局布线 | 注册边界夹具100 MHz STA通过，setup/hold +1.784/+0.175 ns，0违例 | 完整BLDC/PLL/CDC和板级集成时序另验 |
| Ubuntu实跑 | Ubuntu 22.04.5、Icarus 11.0，完整411万拍/错误注入/CDC联动与回归通过 | 首次可选Tcl检查缺依赖，补齐后单独重跑通过，失败记录保留 |

原有功能/综合、布局布线与 Ubuntu 证据，加上固定 10 kHz 配置的独立验证，共十一份带哈希汇总，可用快速检查入口核对。具体覆盖范围见各报告。

## 2. 目录与文件职责

```text
BLDC/
├─ README.md                     本入口：进度、目录、命令、维护规则
├─ doc/                          任务书/原理图、总体设计、模块规格和文字报告
│  ├─ main_hall/                 主系统、Hall、寄存器、结构图及复核记录
│  └─ README.md                  阅读顺序和规格优先关系
├─ archive/                      实验四 WFI 原始压缩备份及逐文件哈希
├─ soc/e203/                     独立维护的 CPU 基础工程、固件、板级工程和检查
├─ firmware/main_hall/           E203 联合仿真的启动、中断服务和外设驱动
├─ rtl/                          自设计电机模块 RTL
│  ├─ bldc_icb.sv、bldc_regs.sv  外设顶层与寄存器
│  ├─ bldc_core.sv               电机域控制及子模块连接
│  ├─ bldc_irq.sv、bldc_break.sv 中断与 Break 锁存
│  ├─ bldc_hall.sv、bldc_speed.sv Hall 采集和测速
│  ├─ bldc_cdc.sv                CDC通道顶层
│  ├─ bldc_cdc_mailbox.sv        单在途邮箱
│  ├─ bldc_cdc_sync.sv           电平/复位同步器
│  ├─ bldc_timer.sv              共享计数、分频、更新时隙/周期事件
│  ├─ bldc_pwm.sv                三相比较及动作请求选择
│  ├─ bldc_pwm_10khz.sv          固定载波顶层、分数使能、帧提交与关断
│  └─ bldc_deadtime.sv           单桥臂死区，顶层实例化三次
├─ sim/                          TB、测试连接顶层和运行脚本
│  ├─ main_hall/                 联合回归与 wave_lab 波形测试
│  ├─ build_cdc/                 可再生编译产物，忽略提交
│  └─ build_timer/               可再生编译产物/错误注入副本，忽略提交
├─ syn/                          独立综合、布局布线夹具/约束及STA自动检查
├─ constraints/                  CDC约束模板和接入说明
├─ verification/                 验证汇总、原始证据和历史归档索引
│  ├─ main_hall/                 regression 回归及接线差异、waves 示例波形
│  ├─ README.md                  汇总、日志、失败记录和适用范围
│  ├─ cdc/                      CDC报告
│  └─ timer/                    独立回归和CDC局部联动
│     ├─ synthesis/             Gowin原始综合报告及首次失败记录
│     └─ pnr/                   实际布局布线STA、SDF及自动判定
└─ tools/
   ├─ main_hall/                由 E203 基础工程生成仿真副本，接入 BLDC 并适配 PLIC
   └─ check_project.py          快速核对文件/文档链接/已有报告的源码哈希
```

`sim/bldc_timer_pwm_harness.sv`只是连线测试顶层，同时供综合使用，不是正式SoC或core。`syn/timer.sdc`是独立timer的10 ns时钟意图；`constraints/bldc_cdc_constraints.tcl`是跨域模板，两者用途不同。现有源码、测试和报告路径保持稳定。

## 3. 编译与检查入口

下列命令均从仓库根目录执行。Windows 使用 `python`，Ubuntu 可替换为 `python3`。仿真需要 Icarus Verilog 的 `iverilog` 和 `vvp`。

主系统与 Hall 使用 Python 3.10 或更新版本。第一条命令跑联合回归，第二条重新生成波形并打开本地页面。无图形界面时去掉 `--browse`。

```powershell
python -B -X utf8 sim/main_hall/check.py
python -B -X utf8 sim/main_hall/wave_lab/run.py --browse
```

下面的 `tools/check_project.py` 核验既有 11 份报告及文档链接。主系统与 Hall 的仿真结果由上面的两条命令单独检查。

```bash
# 只核验目录、链接和已有证据是否匹配当前源码，不跑仿真
python3 tools/check_project.py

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
