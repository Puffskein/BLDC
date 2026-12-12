# BLDC timer / PWM 独立验证报告

首次验证：2026-12-10；布局布线与Ubuntu实跑补充：2026-12-11。版本：V0.5。独立RTL参考模型回归、五类错误注入、真实CDC消费者局部联动、Gowin综合、**注册边界的独立timer/PWM验证顶层100 MHz布局布线STA及Ubuntu实际回归均通过**。完整BLDC/PLL/CDC和板级集成时序尚未验证。

## 1. 交付与规格

| 文件 | 用途 |
|---|---|
| [逐拍规格](BLDC_timer逐拍规格.md) | 实现前冻结ARR=0、启动、PSC、中心端点、事件和同拍优先级 |
| [bldc_timer.sv](../rtl/bldc_timer.sv) | 单个16 bit共享计数器、16 bit PSC、三种对齐、完整周期事件/更新许可 |
| [bldc_pwm.sv](../rtl/bldc_pwm.sv) | 三个17 bit CCR比较、方向等号规则、三相动作选择；不含定时器 |
| [独立自检TB](../sim/tb_bldc_timer_pwm.sv) | 完整周期内已过拍数的数学参考模型，逐拍核对并统计有效拍数/边沿 |
| [CDC联动TB](../sim/tb_bldc_timer_cdc.sv) | 真实CDC与真实timer/PWM，core仅为测试控制模型 |
| [Ubuntu入口](../sim/run_timer_checks.sh) | 顺序执行独立回归和CDC消费者联动，失败非零退出 |
| [综合脚本](../syn/run_timer_synth.py) | Gowin独立综合，保留原始资源/时序估计报告 |

100 MHz单时钟域，分频仅产生使能。ARR=0为单步退化周期；边沿周期=(ARR+1)(PSC+1)，中心ARR>0为2ARR(PSC+1)。启动沿仅装初值，右模式从ARR向下，左/中心从0向上。中心端点不重复，向上比较<、向下比较<=。

`update_slot`与`count_step`是沿前组合信号，`period_evt`是沿后旧周期完成事件。运行更新用新ARR/PSC重载并同步装入三个CCR。STOP优先于cfg_apply，全部活动参数保持、计数整理、PWM请求关闭。公共PWM接口新增run/stop，相关接口表和信号表已同步；CDC RTL、字段布局及保持契约未改。

## 2. 已执行仿真

本节原始环境：Windows、Python 3.10、Icarus Verilog 12.0 (devel)，M时钟10 ns。脚本采用相对ASCII编译路径与超时；无CPU/固件/功率板依赖。后续Ubuntu实际运行见第8节，单独保留日志，不覆盖Windows证据。

独立参考模型不读DUT内部寄存器，也不复制RTL的上/下计数状态机。用64 bit周期内拍数取模、除法和三角波映射求预期计数/方向；PWM按周期相位区间计算。沿前检查step/slot，沿后检查计数、方向、周期事件、活动ARR/ALIGN、三相raw和hi/lo请求；整周期另检查周期长度、有效拍数及边沿数。

| 固定种子 | 检查M拍数 | 计数步 | 完整周期事件 | 配置装入 | 结果 |
|---|---:|---:|---:|---:|---|
| 827765212 | 1,367,292 | 337,707 | 1,357 | 698 | PASS |
| 20261210 | 1,370,041 | 337,807 | 1,363 | 698 | PASS |
| 65535 | 1,377,569 | 338,549 | 1,341 | 698 | PASS |

合计4,114,902个正常回归M拍；每次完整重复定向矩阵并运行180组确定种子随机场景。日志、每次耗时、RTL/TB/运行器/规格SHA-256见[summary.json](../verification/timer/summary.json)。本机完整独立回归约9.5分钟，主要用于最大值的真实逐拍仿真，未通过强制修改DUT计数器跳过等待。

| 覆盖组 | 实际检查内容 |
|---|---|
| 小值矩阵 | 三种模式，ARR=0..5、PSC=0..3，V相CCR穷举合法范围，U=0、W=上限；连续两个完整周期 |
| 默认10 kHz | 左/右PSC=0、ARR=9999；中心PSC=0、ARR=5000；每周期10,000个M拍 |
| 最大ARR | ARR=65535、PSC=0；CCR=1/上限-1/上限，边沿17 bit CCR=65536 |
| 最大PSC | PSC=65535、ARR=0和1，三种模式各完整周期，确认65,536拍才推进 |
| 两者同时最大 | 各模式检查启动及131,073拍有限前缀；没有跑完数十亿拍的完整周期 |
| 更新边界 | 运行中PSC/ARR/三个CCR整组变更，缩短/延长、到ARR=0再恢复、旧周期事件与新周期初值一致 |
| 启停 | 启动初值、首步延迟、run撤销、分频中途STOP、重启完整周期、配置与START同拍 |
| STOP竞争 | 在旧周期边界同时STOP与cfg_apply，旧周期事件被抑制，timer/PWM均保留旧参数，重启核验 |
| 复位 | 运行中异步复位，无时钟沿也关闭请求、清参数/计数；复位与STOP/apply同时出现 |
| 动作选择 | 遍历三相动作全部64种组合，两种同步续流设置，持续检查上下请求互斥 |

合法性检查、保留模式3、非法CCR及运行中修改停机字段的INVALID返回属于未来core；本TB只驱动合法配置许可，不把生成合法测试输入当成core验证已完成。

## 3. 检查器错误注入

运行器在忽略的build目录复制并修改RTL，不修改交付源文件。每次先要求编译成功，再要求仿真以非零退出且包含CHECK失败；不能用编译失败冒充检错成功。

| 注入错误 | 捕获结果 |
|---|---|
| PSC终值条件错误 | 沿前step/slot不符，被检出 |
| 中心回到0后才判周期结束，重复零端点 | 更新许可/周期边界不符，被检出 |
| 右模式应用新配置时重载旧ARR | 新帧初值和PWM不符，被检出 |
| 中心下行把<=误写为< | 三相比较及请求不符，被检出 |
| STOP时仍更新PWM的CCR | 停止样本的raw与保留参数不符，被检出 |

五类预期失败均通过检错验收，失败位置与原始日志保存在[回归汇总](../verification/timer/summary.json)。

## 4. CDC契约与局部联动

[integration_summary.json](../verification/timer/integration_summary.json)：PASS，3,010个M拍检查、7次实际应用、10次源侧完成（含3次ABORTED）。

- 实例化原有bldc_cdc，B约18 MHz，M=100 MHz；timer/PWM使用实际rst_motor_link_no。
- B域影子与冻结包分离，COMMIT后立即改影子；直到源done仍保持本次冻结数据，全部活动字段在同一应用沿更新。
- core控制模型仅持有pending、run、ack、result，无M域全量待应用包副本；运行时等待真实update_slot，并在完成沿后保持结果至下一事务。
- 三种模式分别执行运行更新和在途STOP取消，验证ABORTED不改变活动参数，四相回收后可再次提交。
- 单独断言B域复位，验证实际M域消费者参数/比较/请求同时清零，恢复后新配置可成功。

这补充了真实消费者联动证据；完整core的命令合法性、安全START、旧命令取消、Hall/Break/死区和SoC仍未实现。本次同时重跑原CDC八组功能回归（含负例）、10个控制/2个复位同步器结构审查及约束模板检查，全部通过，见`verification/cdc/`；不是物理CDC/MTBF或STA证明。

## 5. 实际综合与时序估计

工具Gowin V1.9.11.03 Education；器件GW5A-LV25MG121NC1/I0；顶层为仅连线的bldc_timer_pwm_harness。仅`run syn`，通过`set_option -frequency 100`设全局综合目标。原始[综合报告](../verification/timer/synthesis/impl/gwsynthesis/timer_syn.rpt.html)、[模块资源](../verification/timer/synthesis/impl/gwsynthesis/timer_syn_resource.html)、[运行与哈希](../verification/timer/synthesis/summary.json)已保存。

| 项目 | 综合结果 |
|---|---:|
| Logic | 283（139 LUT资源、144 ALU） |
| FF | 121（timer 69、PWM 52） |
| Latch | 0 |
| BSRAM / DSP | 0 / 0 |
| timer LUT / ALU | 121 / 48 |
| PWM LUT / ALU | 18 / 96 |
| 顶层测试端口 / IO buffer | 144 / 144（内部信号暴露所致，不是板级引脚方案） |
| 综合估计Fmax | 170.831 MHz |
| 10 ns目标下最差报告slack | +4.146 ns（综合估计） |
| 关键路径 | timer/arr_active_o_0_s0 → timer/count_down_o_s0 |
| 关键路径逻辑级数 | 8 |

资源用量表列138个LUT原语及1个INV，利用率表合计139 LUT资源，报告沿用利用率表口径。三相只有一个共享计数器；总FF包含活动字段、分频器、计数器、方向/启动/事件状态，无RAM或DSP。

`timer.sdc`记录10 ns时钟意图，但Gowin综合报告的Constraints File为`---`；本轮综合频率目标来自显式`-frequency 100`，不声称该SDC已完成实现约束验证。报告中的布线延迟是综合估计，不是真实布线。测试顶层把core同域内部接口暴露为端口，没有真实源/接收寄存器、完整I/O预算、PLL或板级管脚约束，不能由这份报告推断所有集成路径满足10 ns。

此节保留2026-12-10的综合证据；后续独立验证顶层的布局布线、建立/保持检查见第7节。复位恢复/移除、完整BLDC/PLL/CDC集成时序、物理PWM边沿完整性和功率板测试仍未完成。

首次直接在中文工作区路径运行Gowin时，工具把路径转换为问号并报SP0002。保留[原始失败记录](../verification/timer/synthesis/initial_unicode_path_failure.log)；综合脚本已改为唯一ASCII临时目录，源文件哈希和最终报告仍回存工作区，无需移动用户工程。

## 6. 复现

在`exp/BLDC`目录，Ubuntu：

```bash
sudo apt install python3 iverilog python3-tk
bash sim/run_timer_checks.sh
# 原CDC回归和结构/约束模板检查
python3 sim/run_cdc_checks.py
python3 sim/check_cdc_structure.py
python3 sim/check_cdc_constraints.py
# 已安装Gowin时，独立综合；不运行布局布线
python3 syn/run_timer_synth.py --gw-sh /path/to/Gowin/IDE/bin/gw_sh
```

Windows分别用`python sim/run_timer_checks.py`及`python sim/run_timer_cdc_checks.py`。综合同样用python并传实际gw_sh.exe路径。无须CPU、E203工程或功率板。

每个运行器开始时将汇总置RUNNING，只有预期检查全部通过才写PASS；异常写FAIL并返回非零。旧日志不可替代当前源码：验收时核对各summary中的SHA-256。测试输出保存在verification，编译临时文件在sim/build_timer并由.gitignore排除。

## 7. 2026-12-11：100 MHz布局布线及STA补充

新增[注册边界验证顶层](../syn/bldc_timer_timing_top.sv)，实例化未改动的timer/PWM。95 bit串行可写源寄存器提供全动态配置/动作/控制；47 bit目的寄存器捕获所有DUT输出，再用1 bit寄存器观察校验量。新增143 FF加原有121 FF，总共264 FF，避免内部接口直接占144个物理I/O。`request && update_slot`产生cfg_apply，将timer边界译码→配置装入使能反馈也纳入时序。没有固定ARR/PSC/CCR，也没有对内部数据路径设置例外。

这是实现时序的验证夹具，不是生产core或可下载BLDC工程。外部时钟假设为100 MHz；固定5个测试引脚沿用Primer25K项目位置，实际板载晶振仍为50 MHz。没有接PLL、CPU、功率板或执行下载。

工具与器件：Gowin V1.9.11.03 Education、GW5A-LV25MG121NC1/I0。`run all`完成综合、布局、布线和实际布线STA。原始[布线时序报告](../verification/timer/pnr/impl/pnr/timer.tr)、[资源报告](../verification/timer/pnr/impl/pnr/timer.rpt.txt)、[运行与源码哈希](../verification/timer/pnr/summary.json)、[自动时序判定](../verification/timer/pnr/timing_summary.json)均保留。

| 约束/结果 | 实际值 |
|---|---|
| 时钟 | 单一clk_motor，10.000 ns / 100 MHz |
| setup / hold不确定度 | 0.200 / 0.100 ns |
| 测试输入/输出delay | max 2.000 ns、min 0.200 ns |
| Setup corner | Slow 0.855 V、0°C、C1/I0 |
| Hold corner | Fast 0.945 V、85°C、C1/I0 |
| 最差setup slack | **+1.784 ns** |
| 最差hold slack | **+0.175 ns** |
| setup / hold违例端点 | **0 / 0**，TNS均为0 |
| 布线后Fmax | **121.719 MHz**（报告值） |
| 时钟最小脉宽最差slack | +3.488 ns |
| 分析路径/端点 | 904 / 793（按检查类型统计，不等同于FF数量） |
| 最差setup路径 | dut/timer/count_o_2_s1/Q → dut/pwm/sync_rect_q_s0/CE，包含update_slot/apply反馈 |
| 最差hold路径 | source_q_80_s1/Q → source_q_80_s1/D |
| 夹具整体资源 | 418 Logic、264 FF（263逻辑FF＋1 I/O FF）、306 CLS、5 I/O |

全部8条SDC约束在工具报告中为Actived，包括时钟、不确定度、输入/输出max/min和唯一的外部异步复位false path。**仅rst_motor_ni被排除**，所以本轮不宣称通过复位恢复/移除检查。Recovery/Removal为Nothing to report，不是这两类检查通过的证据。

[自动检查脚本](../syn/check_timer_timing.py)要求真实布线报告、10 ns唯一时钟、setup/hold无违例且最差slack非负、约束全部生效并与交付SDC一致、最小脉宽非负、264个寄存器及路由SDF包含timer/PWM实例。任一项缺失或不符均失败。对违例端点、负setup裕量、失活约束、约束值不符注入4类报告错误，均被拒绝，见[检查器负例](../verification/timer/pnr/checker_negative_tests.json)。

可以表述为“**此器件、此独立注册边界顶层及所列约束下，100 MHz布局布线建立/保持时序通过**”。不能扩展为完整BLDC、真实PLL、真实CDC物理路径、异步保护或功率板通过。SDF已保存，但没有进行SDF回标门级仿真；STA结论不依赖把行为仿真通过当作时序证据。

复现：

```bash
python3 syn/run_timer_pnr.py --gw-sh /path/to/Gowin/IDE/bin/gw_sh
python3 syn/test_timing_checker.py
```

## 8. 2026-12-11：Ubuntu实际回归

在用户提供的Ubuntu虚拟机实际执行[环境校验及运行入口](../sim/run_ubuntu_validation.py)。脚本验证Linux及/etc/os-release的ID=ubuntu，记录内核、工具版本和源码SHA-256；先执行交付的`bash sim/run_timer_checks.sh`，再运行原CDC回归、结构及约束模板检查。最终[完成报告](../verification/ubuntu/completion.json)为PASS，独立[Ubuntu timer汇总](../verification/ubuntu/timer/summary.json)、[局部CDC汇总](../verification/ubuntu/timer/integration_summary.json)、[CDC汇总](../verification/ubuntu/cdc/summary.json)均为PASS。

| 环境/检查 | 实际结果 |
|---|---|
| 系统 | Ubuntu 22.04.5 LTS、x86_64、Linux 6.8.0-149-generic |
| Python / Bash | Python 3.10.12 / Bash 5.1.16 |
| 仿真器 | Ubuntu原生/usr/bin/iverilog和vvp，11.0 stable |
| 三个固定种子 | 827765212 / 20261210 / 65535均PASS，检查拍数和事件统计与Windows一致 |
| 正常逐拍总数 | 4,114,902拍 |
| 五类RTL错误注入 | 全部被检出，预期失败判为检错成功 |
| 真实CDC＋timer/PWM | 3,010拍，7次应用，10次完成含3次ABORTED，PASS |
| 原CDC功能回归 | 7种配置＋1个源数据破坏负例，PASS |
| 源码/展开结构 | 10个电平同步器、2个复位同步器，PASS |
| CDC约束模板 | 10条例外、5组max/min及4个拒绝负例，补跑PASS；不是物理CDC STA |
| timer仿真子进程合计耗时 | 440.694秒，约7.35分钟，不含编译和传输 |

首次运行中，所有RTL及结构检查成功，仅附加CDC约束模板检查因缺少Python Tk绑定失败。保留[首次失败记录](../verification/ubuntu/first_attempt.json)及[原错误日志](../verification/ubuntu/command_3.log)，不把首次总结果改写成PASS。

随后在本任务临时目录下载并解压Ubuntu发行版包`python3-tk 3.10.8-1~22.04`与`tk8.6-blt2.5 2.5.3+dfsg-4.1build2`，通过PYTHONPATH和LD_LIBRARY_PATH加载，不进行系统级依赖安装。原系统已有Tcl/Tk 8.6。包版本和SHA-256、环境变量记录在completion.json。

[补跑入口](../sim/complete_ubuntu_validation.py)严格检查首次失败只发生于缺少Tk的最后一项，复核全部既有成功RTL的源码哈希，再只执行该失败检查。新的[补跑日志](../verification/ubuntu/constraints_recheck.log)为PASS；最终完成报告记录18个源文件哈希、39个原始证据哈希，下载回Windows后再次核对一致。未修改功能RTL/TB，也未把Windows日志当作Ubuntu日志。

新Ubuntu环境先`sudo apt install python3 iverilog python3-tk`，再运行`python3 sim/run_ubuntu_validation.py`即可一次执行全部项目。临时SSH公钥已移除，并验证原公钥不能再登录；本地临时私钥也已删除，见[清理记录](../verification/ubuntu/access_cleanup.json)。虚拟机保持用户控制，没有关闭或改动其现有工程。
