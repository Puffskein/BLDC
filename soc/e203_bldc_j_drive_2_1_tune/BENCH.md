# 2.1 上板检查

**本版已连接实际引脚。** 上电自动启动、自动重试和从内部演练切换到实机输出的功能均未启用。设备突然复位或加载了旧 Flash 程序时，2.1 的联锁不能保证其他镜像的行为。配置前、配置中与失电时的电平需另外核查。

若遇到启动后故障，先停机并确保输出已关断。保留 FPGA 逻辑供电时，按[故障读回单](TRACE.md)保存三相数据。S1 或重新下载会清空记录。采集记录不能优先于紧急断电。

## 第一次检查保留裸板

断开电源再拆接，一体八针同时连接相线与 Hall。先让电机和功率板与 Dock 分离，只保留裸板 USB。高云工程和本次时序核查通过后，用新版 Programmer 的 SRAM Program 验证本次 .fs。关闭重复发送，串口 115200、8N1、无流控。逐条等待回包。

| 步骤 | 操作 | 正常现象 |
| --- | --- | --- |
| 1 | `VERSION`、`STATUS` | 2.1-TUNE、PWM=GUARDED。IDLE、TARGET=0、CCR=0、FAULT=0 |
| 2 | `GUARDSTAT` | ARM=0、TRIP=0、PWM=LOCKED。无 ADC 时无需 OK=1 |
| 3 | `SELFTEST`、`TESTSTAT`、`TESTRESET` | PASS、SRC=SYNTH、合成 TRIP=1，随后 OK TESTRESET，主保护不跳闸 |
| 4 | `STOP`、`STATUS` | 无故障时仍处于 IDLE，目标和 CCR 均为 0 |
| 5 | 观察 S2 急停和输出 | S2 触发停机，六路保持低，禁止自启。未接 Hall 时 CLEAR 可能失败 |

先按[调参读回检查](TUNE.md)验证参数写入与恢复默认，不使能功率输出。

检查六路的逻辑侧信号可查 [接线清单](board19/wiring.csv)。按 U、V、W 顺序，HIN 对应 J7 的 12、11、10 脚，LIN 对应 9、8、7 脚，FPGA 球位 G10/G11/D10、D11/B10/B11。只对已确认的同侧逻辑地测量。不要用接地示波器的地夹接相线、浮动桥点或跨接隔离两侧。参考 [Tektronix 浮地测量说明](https://www.tek.com/en/documents/application-note/three-facets-floating-measurement-solutions)。

## 如何判断保护状态

- 在已确认无相电流且 ADC 有正常供电的测试环境里，`ADCSTAT` 查 READY=1、SYNC=1、SERR=0，SEQ 应递增并可回卷。`ZERO` 等待 64 帧以及新的干净帧，再看 ZERO=1、BUSY=0、BAD=0、FRAME_ERR=0、TRIP=0。`CURRENT` 的差值接近零，只验证偏置。
- `GUARD` 用于监视，`GUARDSTAT` 应显示 ARM=1、LEVEL=0、TRIP=0、PWM=LOCKED。已有合法 Hall 和非零目标时可选 `DRYRUN` 检查内部 8 拍，完成会 STOP，`DRYSTAT` 记录结果。此模式禁止任何引脚驱动。无电机时 Hall 可能无效，不要伪造 Hall 信号。
- `TRIPTEST` 可向已启用的主保护注入故障。预期 `TRIP=1 INJECT=1` 和 `FAULT=12`。`TESTRESET` 只复位自测，`CLEAR` 会拒绝主跳闸。这项测试安排在最后。排除原因、确认功率已隔离再复位，随后需重新校零和显式授权。
- 断开串口不会自动停车。S2 有硬件关断路径。不要用热插拔、短路或堵转制造过流。出现意外动作、重复复位或异常发热，停机并隔离电源，保留日志，勿通过反复复位重试。

## 实际驱动边界

`START` 是持续输出命令，首个控制周期就可能产生脉冲。`RPM` 仅在 IDLE 或 RUN 接受非零值，目标 100 至 2000 rpm，RUN 改速进入 RAMP，回 RUN 才接受下一次改速。`STOP` 或 `RPM 0` 清目标并撤销许可。实机驱动没有自动 8 拍停机。

在把功率级和电机一起投入试验前，需确认本套接线的有效电平、相序与开关死区、ADC 对已知电流的增益及有效采样窗口、功率级实际关断与可控的供电故障能量。原装 12 V 适配器的限流响应未知，本包不据此给出首次带电机启动的安全电流或保证能起转。先用 [仿真波形](WAVES.md) 对照。若 `FAULT=12`，记录 `STATUS`、`GUARDSTAT`、`ADCSTAT`、`STARTSTAT`、`STARTPEAK`、`LIMITLOG`、`STARTLOG`、`TRACE`、`TRACEBAD`、`TRACEPEAK`、`HALL` 和 `HISTORY`，区分注入、硬件跳闸和持续限流。不要根据一次 PEAK 数字反复升高门限。
