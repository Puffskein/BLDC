# BLDC 验证证据索引

执行 `python3 tools/check_project.py` 可核验既有 11 份 BLDC 汇总、相关文件哈希和文档链接。E203 基础工程的验证记录单独保存在 `soc/e203/verification/`。原版备份审计脚本 `tools/check_soc_copy.py` 需要本地实验四压缩包。

## 主系统与 Hall 反馈

[主系统与 Hall](../doc/main_hall/README.md) 的两组仿真单独复现。下面的命令从仓库根目录执行。

| 测试 | 仓库中保留的证据 | 复现命令 |
|---|---|---|
| 外设与 E203 联合回归 | [汇总](main_hall/regression/summary.txt)、[源码摘要](main_hall/regression/sources.json)、[SoC 接入差异](main_hall/regression/soc_changes/) | `python -B -X utf8 sim/main_hall/check.py` |
| CPU 和 Hall 波形专项 | [汇总](main_hall/waves/summary.txt)、[ICB 记录](main_hall/waves/icb.csv)、[波形页](main_hall/waves/index.html)、[判读教程](../sim/main_hall/wave_lab/README.md) | `python -B -X utf8 sim/main_hall/wave_lab/run.py --browse` |

克隆后可用浏览器打开 `verification/main_hall/waves/index.html`。原始 VCD、GTKWave 预设和测试日志与波形页同目录。联合仿真运行 E203 固件，功率输出保持关闭。周期中断用例注入定时器事件，Hall 用例使用模拟输入。板级时序、真实转速和功率输出需要另行验证。

[原版 PLIC 对照用例](main_hall/regression/plic_original.log)保留了领取源 40 后挂起位未清除的预期失败。结合[适配后日志](main_hall/regression/plic_fixed.log)和[原因说明](../doc/main_hall/PLIC.md)复核。

## 原有模块与 CPU 基础工程

| 证据 | 入口 | 已证明的范围 |
|---|---|---|
| 固定 10 kHz PWM | [回归与时序汇总](pwm_fixed10k/summary.json)、[六路波形](pwm_fixed10k/pwm_fixed10k.vcd) | 分数计数、三种对齐、六路死区后输出、停钟 Break 及独立 100 MHz 夹具 STA |
| E203 副本及原版备份 | [源文件审计](soc_base/source_audit.json)、[整理说明](../doc/E203_CPU基础工程整理说明.md) | 备份逐文件一致、原实验四未改动、CPU RTL 裁剪范围受控 |
| E203 CPU 启动 | [SoC 汇总](../soc/e203/verification/soc/summary.json)、[启动日志](../soc/e203/verification/soc/soc_boot.log) | 最小 UART、CLINT/WFI 与清理后的外设总线；未接电机 |
| E203 CPU 布局布线 | [构建](../soc/e203/verification/fpga/summary.json)、[时序/管脚复核](../soc/e203/verification/fpga/timing_review.json) | CPU 基础工程 18 MHz；无 100 MHz 电机域，无新版本实板验证 |
| CDC功能回归 | [summary.json](cdc/summary.json)、[18/100 MHz日志](cdc/18m_100m.log) | 13类场景×7种配置和一个源数据破坏负例；寄存器/core为模型 |
| CDC源码/展开审查 | [structure.json](cdc/structure.json) | 10个控制同步器、2个复位同步器；不是Gowin物理CDC签核 |
| CDC约束模板 | [constraints_template.json](cdc/constraints_template.json) | Tcl语法及模拟端点查询的1个正例/4个负例；不是STA |
| timer/PWM独立回归 | [summary.json](timer/summary.json) | 3个种子、4,114,902个M拍、5类错误注入 |
| CDC＋真实timer/PWM | [integration_summary.json](timer/integration_summary.json)、[日志](timer/integration.log) | 3,010拍、7次应用、10次完成含3次ABORTED；core为测试模型 |
| Gowin独立综合 | [summary.json](timer/synthesis/summary.json)、[运行日志](timer/synthesis/console.log) | GW5A-LV25MG121NC1/I0综合通过，不含布局布线 |
| 综合资源/估计时序 | [原始综合报告](timer/synthesis/impl/gwsynthesis/timer_syn.rpt.html)、[模块资源](timer/synthesis/impl/gwsynthesis/timer_syn_resource.html) | 283 Logic、121 FF、无BSRAM/DSP；估计Fmax 170.831 MHz |
| 独立布局布线 | [运行汇总](timer/pnr/summary.json)、[STA判定](timer/pnr/timing_summary.json)、[原始STA](timer/pnr/impl/pnr/timer.tr) | 注册边界夹具100 MHz，setup/hold +1.784/+0.175 ns，0违例；完整BLDC/PLL/CDC另验 |
| STA检查器负例 | [四类错误注入](timer/pnr/checker_negative_tests.json) | 违例、负裕量、失活或错误约束均不能被误判为PASS |
| Ubuntu实际回归 | [最终完成报告](ubuntu/completion.json)、[timer](ubuntu/timer/summary.json)、[CDC联动](ubuntu/timer/integration_summary.json)、[CDC](ubuntu/cdc/summary.json) | Ubuntu 22.04.5原生Icarus 11.0，全部功能检查通过；源文件与证据哈希一致 |
| Ubuntu依赖修复 | [首次失败](ubuntu/first_attempt.json)、[Tcl补跑](ubuntu/constraints_recheck.log) | 首次仅缺Tk；已有RTL成功结果经过哈希复核，只补跑失败项 |
| 临时访问清理 | [清理记录](ubuntu/access_cleanup.json) | 临时公钥已移除，原公钥登录被拒绝；本地私钥已删除 |
| 历史故障及解决 | [中文路径失败记录](timer/synthesis/initial_unicode_path_failure.log) | 原始SP0002失败证据；现用ASCII临时目录运行 |

## 日志怎么读

- `seed_*.log`是正常timer回归。`psc_off_by_one`、`center_duplicate_zero`、`old_arr_reload`、`center_compare_equal`、`stop_applies_ccr`是五类故意注入错误，出现FATAL是预期检错证据，应结合summary判断。
- CDC的`negative_source_mutation.log`同样是预期失败，不能单凭搜到FATAL就断定交付RTL失败。
- summary为PASS还要核对其中源码哈希；RUNNING、FAIL或哈希不符都不能当作当前版本已验收。
- 独立回归summary内的`not_proven`描述**该份报告自身**的边界。后来的`integration_summary.json`补充局部CDC联动，不能改写旧报告让它声称做过原本没有的验证。
- 综合summary的`build_directory`记录当时的ASCII临时工作目录，可能已不存在；归档入口是本目录保留的报告，相应源码在项目`rtl/sim/syn`中。临时路径不是必须保留的编译依赖。

## 历史文件

2026-12-13 从当前版本移出了 19 个文件。可在[清理前的提交 3d0f195](https://github.com/Puffskein/BLDC/tree/3d0f1954120d621f7939bf7743872579b5fac7b6) 按原路径查看。[发布清单](public_redactions.json) 的 `files` 列出当前脱敏文件，`archived.files` 列出历史文件及其 SHA-256。核对历史文件时使用 `published_sha256`。

- 文档和波形包括旧版 `doc/BLDC_docs.zip`、3 张预览图、`pwm_handshake.vcd` 和配套 GTKWave 视图。当前回归所需的 `pwm_cfg_start.vcd` 与 `pwm_fixed10k.vcd` 仍在仓库中。
- E203 归档包括 [CPU 位流](https://github.com/Puffskein/BLDC/blob/3d0f1954120d621f7939bf7743872579b5fac7b6/soc/e203/verification/fpga/impl/pnr/e203_primer25k.fs) 和 12 个 Gowin 输出文件。原构建和时序汇总保留了该位流的哈希。复核时请取回当时的位流。当前版本仍保留资源报告、管脚报告和时序正文。

## 证据保留规则

保留各项汇总、回归和错误注入日志、校验所需的综合报告及上述历史失败记录。`sim/build_cdc`、`sim/build_timer`、旧`syn/build_timer`及`__pycache__`为可再生缓存，源码清单中不能引用它们作为唯一实现。

pnr目录保留工具加密综合网表、实际布线SDF、约束和原始STA；没有交付可上板BLDC镜像。独立夹具100 MHz布局布线及Ubuntu实跑通过，不能替代完整core/SoC/PLL/CDC、死区/Break或电机实物证据。原170.831 MHz综合估计和新增121.719 MHz布线后值分别记录。

Ubuntu的summary.json/first_attempt.json保留缺Tk时的FAIL，最终状态以completion.json及补跑日志为准。不要删除失败记录或把它手工改成PASS；Windows与Ubuntu功能证据分别保存。
