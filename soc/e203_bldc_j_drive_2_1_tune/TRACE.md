# J-DRIVE-2.1-TUNE · 启动故障怎么查

**直接看图**　用浏览器打开 [三相采样查看页](tools/capture.html)，粘贴 HISTORY= 至 END HISTORY 的完整回包，点“解析记录”。默认数据来自仿真。页面离线使用，不会读写串口。

确认 `VERSION` 包含 `FW=J-DRIVE-2.1-TUNE` 和 `LIM=160,240,600`。本版保留 2.0 的两段滚动记录。运行时门限看 LIMITSTAT，本次记录采用的门限看 STARTSTAT。按[调参说明](TUNE.md)解读控制周期。观察逻辑不参与保护决策。

## 停机后先读记录

出现异常，优先停机并隔离功率。以下命令只做查询。逻辑仍有供电时，先保存串口原文，再复位或重配。不要在保存前按 S1、重新 GUARD 或重新校零。记下是否先按了 S2 或切断了 12 V，断电后可能多出失效帧。

```text
STATUS
GUARDSTAT
ADCSTAT
STARTSTAT
STARTPEAK
LIMITLOG
STARTLOG
TRACE
TRACEBAD
TRACEPEAK
HALL
HISTORY
```

115200、8N1、无流控，逐条发，关掉自动发送。分别等到 END LIMITLOG、END STARTLOG。最后一条会返回 `HISTORY=` 开头的头部、最多 64 行 `Hxx=` 及 `END HISTORY`。等收完再发其他命令。若遇紧急停机，STOP 优先，可能中断导出。确认已停机且仍在原监视记录时，可重读。不要为补全串口记录重复启动电机。

四条记录查询都要求内部停止、`STATE=IDLE` 或 `FAULT`、`ARM=0`、`PWM=LOCKED`。HISTORY 还需要尾帧采集结束，未满足时回 `ERR STATE`。若 `ERR PROFILE`，检查固件与硬件寄存器标记。记录不会因查询消失，S1、断逻辑电或重新下载会清空，下一次成功 GUARD 会覆盖两个历史窗口和 TRACEPEAK。

## 一次看懂 A、B 两窗

把从 HISTORY= 到 END HISTORY 的完整原文以 UTF-8 另存为 uart.txt，保留换行。从解压根目录执行，不需要连接串口。

```bash
python3 -B tools/history.py uart.txt --csv history.csv
python3 -B tools/history_wave.py uart.txt --out wave
cd wave
gtkwave history_A.vcd history_A.gtkw
gtkwave history_B.vcd history_B.gtkw
```

命令行表格的 `*`、CSV 的 `trigger=1` 和 GTKWave 的 trigger 指同一行。Hxx 是十六进制物理地址，直接按导出顺序看，跨 H1F 或 H3F 回绕属于正常现象。若日志不完整，单独保存一次完整导出再解码。

| 窗口 | 触发点 | 重点查看 |
| --- | --- | --- |
| A | GUARD 期间、驱动已请求，首个有效帧的最大绝对偏差 ≥400 码 | 400 是旧界线，专用于观察。先看相邻几个槽，再对照每隔 5 帧的同一槽，判断峰值是否反复落在同一位置。若从未触发，保留结束前最多 32 帧且没有星号 |
| B | 首次硬件跳闸，若无跳闸则记录撤销监视 | 对照 TRACE、FAULT 与 TRIP。正常 STOP、DRYRUN 结束和固件限流停机也会标记 B。撤销监视可能晚于实际封锁，B 的星号不等于功率管关断沿 |

每窗最多 32 行。正常收满时为触发前 23 行、事件本身和之后 8 帧。稳态每帧 20 μs，即触发前约 460 μs、后约 160 μs。两窗可以相互重叠，也可能相隔很远，不能拼成连续的 64 帧。等不到后续帧时约 409.6 μs 结束并标记 timeout。没有对应 ADC 帧的事件行 `frame=0`，三相差值为空。缺失的采样上下文显示空白或 X，不沿用上一帧。

- `du/dv/dw` 为同一帧 U/V/W 原始码减各自零点。无效帧不换算。缺失帧、通道偏置和硬件滤波都可能影响判断。检查 `seq` 的连续性，16 位计数会回绕。单独的 HALL 回包是查询时的快照，HALL SEQ 与 ADC SEQ 独立。
- `context=1` 时，`hall_cba`、`hall_seq`、`phase_ok`、`hi_wvu/lo_wvu` 和 `permit` 取自内部 SCK 第三下降沿约 20 至 30 ns 后的观察点。HI/LO 由左至右为 W、V、U，最右位是 U。观察点取在板级原始安全复位最终屏蔽之前。复位、异步保护或输出联锁动作时，记录的命令可能与引脚不同。不能从内部命令直接推断栅极或相电流。
- 仅在 `run=1` 且上下文有效时解读载波位置。每 100 μs 有 5 个采样槽，`slot` 为 0 至 4，`tick10ns` 从载波起点计时，每格 10 ns，133 对应约 1.33 μs。它与 PWM 比较器的 7500 满刻度不同。停机时该计数自由运行。
- `drive/sync/pend/ccr` 和故障位随完成帧在 sys20 域记录，比上述观察点约晚 13.5 μs。`mon` 表示此帧进入有效监视样本集合，`post` 表示该帧判定前硬件已经跳闸。两窗均冻结监视开始时的零点。GTKWave 的 history_A/B 横轴只看 record_index，采样间隔内的六路为 X。测真实时宽请看示波器，仿真时宽请用 [SoC 波形](WAVES.md)。

## 根据串口区分故障

| 结果 | 如何解释 |
| --- | --- |
| `TRIP=1`，`TRACE=TRIP CAUSE=OVER` | 至少一个有效相偏差达到 600 码。先比对 B 星号行与首跳 SEQ，再查看触发前后的相邻帧 |
| `TRACEBAD=BAD POST=0` 或 `POST=1` | 前者在跳闸前或同拍失效，后者是跳闸后首次失效。查 MASK、断电先后和帧状态 |
| `FAULT=12 TRIP=0 TRACE=NONE` | 可能是持续限流触发软件停机。看 TRACEPEAK、A 的触发和 B 结束处。核对 STARTLOG 连续 10 拍的 LV 和 CNT，双窗本身无法覆盖所有控制拍 |
| 其他故障码 | 查 [UART 故障表](UART.md)。S2、非法 Hall 等单独造成的停机可能没有 ADC 跳闸记录 |

## 保护分级与仿真例子

监视已启用、校零有效且采样健康时，下表按默认或闭环固定门限对三相同帧最大绝对偏差分级。若改过启动门限，先看 STARTSTAT 的 L1、L2 和 STARTLOG 的 LV，固件每个控制周期取区间最高等级。

| LEVEL | ADC 码差绝对值 | 动作 |
| --- | --- | --- |
| 0 | 0 至 159 | 正常控制 |
| 1 | 160 至 239 | 不超过上次已应用的 CCR |
| 2 | 240 至 599 | CCR 上限为上次已应用值减 30，最低为 0 |
| 3 | ≥600，或监视中采样失效等 | 硬件锁存跳闸，封锁输出 |

[降额回放](verification/uart_drive-limit.log)采用 1.9 实测的单帧 `−471,+252,+212`。后续 470 码由仿真刻意维持，即使 CCR 已为零也继续注入。应用值 120 → 90 → 60 → 30 → 0，十个受限周期约 100.11 ms 后停机，FAULT=12、TRIP=0。[查看解码](verification/history_limit.txt)。

[硬跳闸](verification/uart_drive-trip.log)在第 4238 帧注入 −599 码，触发 A 并降额，第 4253 帧 −600 码触发 B 和硬件跳闸。之后测试台继续注入 752 码和 W 相贴轨故障。普通 PEAK 和 BAD 改变，首跳与首个无效帧单独保留。[查看解码](verification/history_trip.txt)。

两组均为数字仿真。门限单位是 ADC 码差。600 码约合标称 96.68 mA，详见[换算边界](MOTOR.md)。此前仅有单帧证据，无法保证真实峰值、实机启动能力或功率级关断。

## 字段与寄存器

- `TRACE` 保存首个主保护 TRIP 对应的事件。`TRACEBAD` 记录监视或已跳闸、且此前零点仍有效时的首次失效。两者均保留到逻辑复位。监视开始到首次跳闸或撤销期间，`TRACEPEAK` 记录偏差最大的有效帧，等值保留最早帧。它也可能来自监视空闲段或 DRYRUN。下一次成功启用 GUARD 会重新开窗。
- `SEQ` 是系统完成帧计数，16 位回绕。`FRAME=1` 表示有帧完成，可能是坏帧。无帧时 SEQ 为最近计数，RAW 和 DELTA 为 NA。三项顺序均为 U、V、W，ZERO 是当时的偏置，DELTA 是有效原始码减偏置。`CAUSE=VALID` 只说明帧有效，仍可能触发 1 或 2 级限流。
- `DRIVE` 是实际驱动请求，`SYNC` 是驱动同步反馈，与 ADCSTAT 的采样同步含义不同。`CCR` 是保护判定沿前在 sys20 已收到确认的 U 相配置值，尚无有效确认时为 NA。`PEND=1` 代表当时还有配置事务。它们不能代替 ADC 采样保持时刻的实际引脚波形。
- MASK 按十进制显示。0 为 VALID，1 为 OVER，2 为 FRAME 前导错误，4 为 RAIL 任一相小于 8 或大于 4087，8 为 STALE 约 51.2 μs 未完成新帧，16 为 SYNC，32 为 LINK，64 为 INJECT，128 为 CPU 控制超时，256 为 OTHER。多个同时发生时 CAUSE 为 MULTI，MASK 为相应位之和。
- 基址 0x10040000。首跳、首次失效、最大有效帧的偏移分别是 0x80、0x94、0xA8。每组 +0x00 为元数据，位 31 至 16 是 SEQ，15 至 9 依次是记录有效、有帧、此前已校零、DRIVE、PEND、CCR 有效、SYNC，8 至 0 是 MASK。+0x04、+0x08、+0x0C 各存一相，位 23 至 12 是零点，11 至 0 是原始码。+0x10 位 17 是 POST，低 17 位是 CCR。读回逻辑不在保护关断的串行路径上。
- HISTORY 头偏移 0xC0、0xC4 分属 A、B。位 31 为任一窗口忙，30 为触发，29 至 24 为条数，23 至 19 为下一写入位置，18 至 14 为触发位置，13 为尾帧超时。0xC8 低 24 位存 V/U 零点，0xCC 低 12 位存 W 零点。0xD0 写行号 0 至 63，0xD4 至 0xE0 依次读一行的四个 32 位字，低字在前。精确解码见 [history.py](tools/history.py)。
