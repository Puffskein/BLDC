# J 版的 E203 串口命令

## 选择工程

| 工程 | Hall 和 BREAK 从哪里来 | 串口何时可用 |
|---|---|---|
| [5 脚自检](../gowin_prj/e203_bldc_soc.gprj) | GPIO 回环模拟 Hall 和 BREAK，同时保留 S2 | 自检成功打印 `BLDC_OK`。建议先用这个工程验串口 |
| [19 脚外部接口](../board19/e203_bldc_soc.gprj) | Hall 走外部引脚，S2 直接进 Core | [外部测试台](../board19/tb_external.sv) 依次给出 001 → 011 → 010 → 110 → 100 → 101 → 001，再触发 S2。缺少这些条件就不能按预期结束自检 |

5 脚工程没有 HIN/LIN 引脚，19 脚工程的 `MOTOR_OUTPUT_ENABLE` 默认为 0，六路高阻。串口阶段保留 BREAK 故障，`RPM` 只保存目标值。当前未实现软启动、速度闭环或电机实测。

## 先走一遍

通信使用 115200 波特、8 个数据位、无校验、1 个停止位、无流控。等待 `BLDC_OK`，每次发一行 ASCII 文本，等收到一整行回复后再发下一条。发送端可以用 CR、LF 或 CRLF 结束一行，回复以 CRLF 结束。空行会被忽略。

| 电脑发送 | E203 回复 | 检查重点 |
|---|---|---|
| `rpm 1200` | `OK RPM 1200` | 命令大小写均可，CPU 保存目标值 |
| `RPM 65536` | `ERR RANGE` | 拒绝超范围的数字 |
| `STATUS` | `TARGET=1200 RUN=0 FAULT=1` | 上一条错误输入没有改变 1200，电机域仍处于停机状态 |
| `STOP` | `OK STOP` | 目标归零，写 STOP 并确认运行位已清零 |
| `STATUS` | `TARGET=0 RUN=0 FAULT=1` | 目标和运行状态均为 0，BREAK 故障保留 |
| `HELP` | `RPM 0..65535 \| STATUS \| STOP \| HELP` | 列出支持的命令 |
| `RPM 0` | `OK STOP` | 与 STOP 共用停机流程 |

`TARGET` 来自固件变量 `target_rpm`，单位为转/分。每次 `STATUS` 都通过 ICB 重新请求快照，再从 `SNAP0[21]` 读出 `RUN`，从 `SNAP0[27:24]` 读出十进制故障位掩码 `FAULT`。自检最后触发了一次 BREAK，所以本例的位 0 保持置位。当前命令集不清除故障，也不启动电机。再次验证运行中关断请看原自检的图 05。

## 从引脚到固件

1. [5 脚顶层](../rtl/boards/primer25k/e203_primer25k_top.v) 和 [19 脚顶层](../board19/e203_primer25k_top.v) 都把 `uart_rx` 接入 GPIO 16，GPIO 17 输出 `uart_tx`。FPGA 的 RX 为 B3，TX 为 C3。固件选用 UART0 复用功能。20 MHz 时钟下 `DIV=173`，每位 174 拍，位宽 8700 ns。
2. [主程序](../firmware/base/src/main.c) 先按原流程处理八次 BLDC 中断，使用 PLIC 40。自检通过后，`console()` 屏蔽 BLDC 中断，启用 UART0 接收中断，使用 PLIC 3。两个阶段分开运行。
3. RX 水位设为 0。收到字节后，UART0 触发中断唤醒 CPU。`handle_m_ext_interrupt()` 认领 3，`uart_rx_irq()` 检查 `IP.RXWM`。只要 FIFO 非空就读一次 `RXFIFO`，把低 8 位存进 64 字节环形队列，处理完再向 PLIC 写回 3。
4. 主循环用 `uart_next()` 取字节，交给 [uart_feed()](../firmware/base/src/uart_command.c)。只有读到行尾才解析并执行。没有数据时 CPU 进入 WFI 等待下一个中断。
5. 主循环维护目标值、发送回包，按需要通过 [BLDC 寄存器](../firmware/base/src/bldc.h) 提交 STOP 或 SNAP_REQ。每次提交前先清对应 FLAGS，随后等待完成。串口中断处理程序只负责收字节。

## 输入边界

- `RPM` 后用空格或制表符分隔无符号十进制整数。允许前导零、首尾空白。0 到 65535 是本协议的数值范围，电机的实际调速上限还需按硬件确定。
- `ERR CMD` 表示未知命令、缺少参数、非法字符或参数格式错误。`ERR RANGE` 表示数字超范围。
- 一行最多 31 字节，含空白，不计行尾。超长返回 `ERR LONG`。软件队列溢出会清空积压数据，丢弃残行并在下一个收到的行尾返回 `ERR RX`。重新发送完整命令。该错误只检测软件队列溢出。
- 输入错误不会改目标值。若自检或硬件事务失败，固件进入原有的 `FAIL xx` 停机流程。

## 怎么复测

在 `soc/e203_bldc_j_hall_reload` 下，使用 Python 3.10 以上和 Icarus Verilog。包内已有 20 MHz 的 ITCM 镜像。修改 C 文件后，先将带 Newlib 的 `riscv-none-elf-gcc` 工具链加入 PATH，运行 `python -B tools/build_firmware.py`。也可以通过 `--prefix C:/path/bin/riscv-none-elf-` 指定前缀。

```sh
python -B tools/prepare_primer25k.py --check
python -B sim/run_timing.py --soc
python -B board19/run.py --suite all
python -B diagnostics/run_board_reset.py
python -B diagnostics/run_mailbox.py
python -B tools/check_results.py
python -B board19/compare.py --functional
```

这两套 SoC 测试共用 [串口主机与监视器](../sim/uart_console.svh)。5 脚和 19 脚默认高阻配置都检查完整命令序列。19 脚的临时使能配置仅在仿真中检查自检、非法 Hall 和 S2，不进入串口交互测试。两套日志分别在 `verification/soc/tb_soc_bldc.log` 与 `verification/external_soc/cpu0.log`。此次两者都记录了 `UART RX bytes=52 claim3=52 complete3=52 STOP=2 SNAP=4`。收发测试逐条等待回包，其他发送节奏下中断可以一次读多个字节。

[整机测试台](../sim/tb_soc_bldc.sv) 从 RX 引脚按标称波特率发送文本，检查 FIFO 读出值、PLIC 认领与完成、ICB 写入，再从 TX 引脚逐位解码回复。查看 `verification/soc/tb_soc_bldc.log`，搜索 `UART reply verified`。其中还包含一个二进制字节 0xA5 加换行的反例，应返回 `ERR CMD`。两次停止请求和两次状态查询一共触发两次 STOP 和四次 SNAP。

打开 `verification/timing/index.html` 的图 12，或在 `verification/timing` 中运行 `gtkwave soc/cpu_irq.vcd 12_uart_rx.gtkw`。先看首字节小写 r 到达后 `rx_valid` 和 `uart_irq` 拉高，再看 `uart_claims` 加一、`rx_pop` 出现脉冲、`consumed_byte` 变成 `0x72`，最后 `uart_completes` 加一。整行回包在收到行尾之后出现。

仅检查 [解析器的边界用例](../firmware/base/tests/test_uart_command.c) 时，可以在同一目录使用本机 GCC。Windows 下将最后一行改用 `.\firmware\base\build\test_uart.exe`。

```sh
gcc -std=c11 -Wall -Wextra -Werror -Ifirmware/base/src firmware/base/src/uart_command.c firmware/base/tests/test_uart_command.c -o firmware/base/build/test_uart
./firmware/base/build/test_uart
```
