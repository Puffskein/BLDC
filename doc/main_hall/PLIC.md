# E203 外部中断 40 的接线、验证与启动

## 先区分三个编号

| 编号 | 含义 | 在哪里确认 |
| --- | --- | --- |
| O13 | CPU 通过 ICB 访问 BLDC，窗口为 `0x10040000–0x10040FFF` | [prepare_soc.py](../../tools/main_hall/prepare_soc.py) 中的 `peripheral` |
| 40 | PLIC 中的 BLDC 中断源，复用原 PWM0 的第 0 路中断线 | `e203_subsys_plic.v` 的 `plic_irq_i_39`，`sirv_plic_top.v` 的 `io_devices_0_39` |
| 11 | E203 机器模式外部中断的原因号，RV32 对应 `mcause = 0x8000000B` | [boot.S](../../firmware/main_hall/boot.S) 中的 `trap_entry` |

CPU 写控制命令、申请快照和清外设事件都走 O13。电机域的挂起位与使能位按位相与，再做归约或，输出保持到软件处理。电平同步到系统时钟后通过 `pwm0_irq_0` 进入 PLIC。原包装器在输入拼接的最低位插入常数 0，编号 39 的输入对应 ID 40。PLIC 通过 `plic_ext_irq` 通知 E203。功率板上无需另接一根 CPU 中断线。

## 调试时看哪些寄存器

以下为 hart 0 使用的 32 位地址。

| 地址 | 作用 | 单源验证值 |
| --- | --- | --- |
| `0x0C0000A0` | ID 40 优先级 | 写 1 |
| `0x0C001004` | ID 32–63 的 pending 字 | 观察 bit 8，claim 后自动清零 |
| `0x0C002004` | ID 32–63 的使能字 | 读改写置 bit 8，掩码 `0x100` |
| `0x0C200000` | 目标优先级阈值 | 写 0，优先级必须严格大于阈值 |
| `0x0C200004` | 读 claim、写 complete | 读到 40，处理后写回 40 |

原 BSP 的 `PLIC_enable_interrupt` 使用字节偏移。源 40 会访问 `0x0C002005`，当前 PLIC 在该地址没有译码，测试中使能字仍为零。[单源测试固件](../../firmware/main_hall/main.c) 独占 PLIC，先清空使能字再写入 `0x100` 并读回。多个外设共用 PLIC 时，改用对齐的整字读改写以保留其他源的使能位。CPU 还需打开 `mie.MEIE` 和 `mstatus.MIE`。

中断处理按以下顺序完成。

1. 读取一次 claim。0 表示无可领取的中断。只对实领的非零 ID 做 complete。
2. 对 ID 40，申请新的 BLDC 快照，依据挂起位处理事件。对已处理的外设位发写 1 清除命令，等电机域确认。PLIC 的 pending 与外设的挂起位分属两个位置。
3. [驱动](../../firmware/main_hall/bldc_drv.c) 对命令完成设有轮询上限。测试固件记录超时并屏蔽中断。将已领取的 ID 写回 complete，网关才能接受下一次请求。若期间出现新事件使请求持续为高，允许网关再次发起中断。
4. 在没有新事件时检查 IRQ 保持低，再注入第二次事件。一个挂起位可以合并多次同类事件，测速要看硬件时间戳。

## 已复现的原始 RTL 问题

`sirv_plic_top.v` 将 `PLIC_ICB_RSP_FLOP` 配成 1。读命令握手时，输出寄存器 `icb_rsp_rdata` 中仍是上一笔数据。原 `sirv_plic_man.v` 第 517 行用它生成清除信号，导致 CPU 虽然读到 40，PLIC 内部的 pending[40] 却可能没有清掉。

[测试台](../../sim/main_hall/tb_plic40.sv) 特意在 claim 前读取 pending，让上一笔返回值固定为 `0x100`。使用原始 `sirv_plic_top`、真实电平网关和寄存器级，其他输入全置零。两组仿真都使用同一套激励。

| 检查项 | 原始工程 | 集成副本 |
| --- | --- | --- |
| claim 返回 ID | 40 | 40 |
| claim 握手时的清除信号 | 0 | 1 |
| 随后读取 pending 字 | `0x100`，测试在此失败 | 0 |
| 拉低源后 complete，再注入第二次事件 | 未继续 | 两次均恰好触发一次，第二次应答停顿 3 拍也通过 |

[fix_plic.py](../../tools/main_hall/fix_plic.py) 只将这处比较对象替换为本次送入响应级的 `rsp_rdata`。它由集成脚本调用，重复应用不会追加修改。原工程保留。此测试的输入为已经同步的电平，ICB 主机由测试台模拟。外设写 1 清除用降低输入模拟。该测试单独证明 PLIC 的行为，不覆盖真实 CPU 取指、完整跨域链路、时序收敛或上板。

## 复现两组仿真

在仓库根目录执行以下命令，需 Python 3.10+、Icarus Verilog 和 vvp。

```powershell
python -B -X utf8 sim/main_hall/check.py
```

[回归脚本](../../sim/main_hall/check.py) 使用同一测试台依次验证基础版与集成版。基础版必须复现 claim 返回 40 后 pending 位未清除的指定失败。集成版必须连续领取两次 40 号中断且无重复。两者都符合预期，脚本才继续运行 E203 固件测试。可对照[基础版记录](../../verification/main_hall/regression/plic_original.log)、[修复版记录](../../verification/main_hall/regression/plic_fixed.log)与[逻辑差异](../../verification/main_hall/regression/soc_changes/rtl/core/sirv_plic_man.v.diff)。

## CPU 启动与固件

[boot.S](../../firmware/main_hall/boot.S) 在机器模式关闭中断，设置栈、全局指针和直接模式的 mtvec，将初值从 ITCM 复制进 DTCM，清零 BSS 后调用 `main`。外部中断入口保存全部 16 个由调用方保护的整数寄存器，调用普通 C 函数 `void handle_m_ext_interrupt(void)`，恢复后执行 `mret`。处理函数遵循 ILP32 ABI，保持中断不嵌套。其他异常停在 `unexpected_trap`，可查 `mcause` 与 `mepc`。

[链接脚本](../../firmware/main_hall/itcm.ld) 使用从 `0x80000000` 开始的 16 KiB ITCM 和从 `0x90000000` 开始的 16 KiB DTCM，栈顶为 `0x90004000`，为栈至少留 2 KiB。使用 Zig 0.13 自带的 Clang 与 LLD，可在仓库根目录运行以下命令。将 `zig` 换成实际可执行文件路径即可指定本机工具。

```powershell
python -B firmware/main_hall/build_fw.py --zig zig --out firmware/main_hall/build
```

[构建脚本](../../firmware/main_hall/build_fw.py) 读取同目录的启动文件、`bldc_drv.c` 和 `main.c`，按 RV32IMA/Zicsr 编译，不依赖原 BSP 或 libc。生成 `bldc.elf`、`bldc.map` 与 `ram.hex`，后者按物理加载地址排布，补零到 2048 个 64 位字。原 SoC 的 `e203_itcm_ram.v` 按仿真运行目录解析 `../firmware/base/build/ram.hex`，完整 CPU 仿真需要确认集成副本加载了新镜像。
