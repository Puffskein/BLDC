# E203 CPU 基础工程整理说明

日期：2026-12-12。

本次从实验四最终 WFI 上板版本建立独立副本，作为 BLDC 的 CPU/SoC 起点。CPU 执行核心、指令集配置、ITCM/DTCM 容量保持不变，主要清理实验四显示和按键应用。

## 目录与来源

| 位置 | 用途 |
|---|---|
| `exp/experiment4_e203_led4/extensions/board_download_20261207/e203_button_irq_wfi/` | 原始工程，未修改 |
| [原版压缩备份](../archive/README.md) | 完整 306 文件快照及 SHA-256，不另存解压副本 |
| [soc/e203](../soc/e203/README.md) | 清理后的独立工作工程，后续在此接入电机外设 |
| [rtl](../rtl) | 已完成的自设计 CDC、timer/PWM，保持原路径和验证证据 |

工作副本没有与实验四目录建立链接或自动同步。修改新工程不会改变原实验四工程。

## 修改范围

| 内容 | 处理 | 原因 |
|---|---|---|
| `led4_icb.sv` 与显示端口 | 删除工作副本中的实现、五层连接及板级管脚约束 | BLDC 当前不需要数码管外设 |
| GPIO0/1 加减按钮 | 删除板级端口与约束，输入默认无效电平；保留 GPIO 控制器 | 移除计数应用专用连接，保留后续通用 GPIO 能力 |
| 计数、回绕、按键消抖固件与 TB | 移除；用最小 UART＋CLINT/WFI 启动验证替换 | 新工程不继续执行实验四功能 |
| 旧 ELF、HEX、位流、PASS 日志 | 只存在原始备份；工作副本重新生成本版产物 | 避免源码与镜像、结论不匹配 |
| 原显示地址窗口 O13 | 保留译码，接有背压处理的单响应错误端点 | 误访问返回 ICB 错误，避免悬空等待；尚未分配给 BLDC |
| CPU、存储器、PLIC、CLINT、UART、GPIO、WFI | 保留 | 后续换相固件、串口控制、故障中断和定时工作需要 |
| E203 原带其他外设/调试源码 | 保留 | 本次只清理实验四增量，不扩大到 CPU 架构裁剪 |
| 固件构建路径 | 改为 `firmware/base/`，同步 ITCM 初始化路径及构建脚本 | 明确新工程用途，Windows/Ubuntu 使用同一 Python 入口 |

所有省略的原文件均能从备份恢复。逐文件变化清单见 [source_audit.json](../verification/soc_base/source_audit.json)。

## 启动复位补强

新的验证使用真实板级顶层和 50→18 MHz 的理想 PLL 测试模型。首次运行在 UART 输出启动字符串后超时：RTC toggle 为未知值，CLINT 的 `mtime` 随后被未知值污染，未进入定时中断。诊断证据见 [rtc_diagnostic.log](../soc/e203/verification/soc/rtc_diagnostic.log)。

原接法在 PLL 锁定后仅等 16 个系统时钟便释放 SoC 复位，而 `/512` RTC 此时还没有第一个上升沿；原工程启用的 `test_mode` 又会绕过 AON 的同步释放。新副本把这一等待改为 2048 个系统时钟，确保复位有效期间至少经历 4 个 RTC 上升沿，再释放 SoC。原 CPU 和 AON 模块源码未修改。

启动 TB 检查 RTC 复位边沿数、复位后的已知信号、实际 UART 字节、两次机器定时中断、WFI 停留和定时器停用后不再中断。这属于新副本的启动验证；不能据此反推实验四已经上板的原工程必然存在实物故障。

## 验证入口与边界

- [CPU 工程 README](../soc/e203/README.md)：Ubuntu/Windows 的固件、RTL、SoC 和 Gowin 命令。
- [SoC 结果](../soc/e203/verification/soc/summary.json)：各检查的退出码、耗时和对应源码哈希。
- [Gowin 构建](../soc/e203/verification/fpga/summary.json) 与 [时序/管脚复核](../soc/e203/verification/fpga/timing_review.json)：构建与时序结论分别记录。
- [原版及改动审计](../verification/soc_base/source_audit.json)：原版未修改、备份一致、CPU RTL 修改范围受控。

这个工程目前只有 18 MHz CPU/ICB 与既有 RTC 域，板级端口仅时钟、复位、UART。100 MHz 电机域、BLDC 寄存器/CDC、Hall、换相、死区、Break、PWM 引脚和电机运行均未接入。新副本也尚未重新下载实板；原版上板结论不直接继承。本轮在 Windows 执行检查，Ubuntu 命令已经提供，Ubuntu 实跑需单独留存结果。
