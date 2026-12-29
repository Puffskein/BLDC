# 2.1 离线验证

测试台运行随包 E203 固件，连接模拟的 UART、ADC 与 Hall。另一组 C 测试用独立的简化机械模型。没有烧录或操作电机。串口日志中的 MODE=REAL 表示走输出分支，仿真中六路仅为模拟引脚。访问[调参说明](TUNE.md)和[GTKWave 指南](WAVES.md)。

## 首先看三份控制记录

| 记录 | 输入条件 | 核对结果 |
| --- | --- | --- |
| [默认起转](verification/start_4130.csv) · [UART](verification/uart_drive-4130.log) | 461 后九拍干净，再十拍 167 | 第 1 拍 120→90。第 11 至 20 拍保持 180，随后 FAULT=12、没有硬跳闸 |
| [只改 L1](verification/start_tuned.csv) · [UART](verification/uart_drive-tuned.log) | 同一输入，L1=170 | 同样首拍降额。后十拍继续增加至 280 后测试台主动停机。两组都没有实时电机模型 |
| [接管前后](verification/start_crossover.csv) · [UART](verification/uart_drive-crossover.log) | 启动 L1=170、L2=250，持续 167，随后 240 和 600 | 第 5 拍接管 160→160。第 6 拍同为 167，按固定等级保持。第 7 拍 240 降至 130。随后 600 锁存跳闸，启动峰值仍保留 167，首跳记录为 600 |

[逐拍比对](verification/startup_audit.log)核对这三组共 47 拍 UART 日志与 ADC_LIMIT 读数、控制状态和波形。三组输入均为人为给定。第一、二组只采用既有记录的代表性数值，缺失时段按指定假设合成。改值用于检查逻辑分支，未据此标定电机。

## 已通过的检查

- [ADC 与寄存器](verification/adc.log)检查三路采样、校零、监视、TUNE 整字写入、范围、联锁、读区间时同拍到样及 512 组引脚许可组合。
- [基础串口](verification/uart.log)覆盖空日志、格式错误、边界和恢复默认。[反例](verification/negative/uart.log)仅在临时自测通路制造错误，确认固件能报错且外部锁低。[内部演练](verification/uart_timeout.log)验证独立等级、8 拍日志与空过滤结果。
- [连续降额](verification/uart_drive-limit.log)和[硬跳闸](verification/uart_drive-trip.log)分别确认控制停机和 600 码关断。后者在第四次控制更新后触发，因此 STARTLOG 只有 4 拍，STARTPEAK 为 600、T=5。两份 HISTORY 各含两个 32 行窗口。
- [电机控制域](verification/drive_audit.log)检查引脚互锁、换相、STOP、S2、非法 Hall、复位、无边沿、看门狗与关断。另有监视注入、运行中注入和 S2 等场景。波形中新增 startup_level、tune_hold 和 tune_reduce。
- [整机启动](verification/uart_drive-run.log)由测试台产生顺序 Hall。H0=5、H1=4、FIRST_US=25011、FIRST_CCR=140、RAMP_T=5。第 307 拍到 RUN，US=3072947。后续读到 TARGET=800、REF=800、RPM=800、VALID=1、CCR=166、FAULT=0。在线改至 1200 后确认进入 RAMP，再用 RPM 0 停机，起转摘要仍保留。
- [独立模型](verification/model.log)检查 800→1200→600 rpm 全程、PI 连续性、参考斜坡、跟踪和停机。模型参数不能直接当作这台电机的增益和负载。
- [仿真构建警告](verification/verilator.log)保留 E203 JTAG 状态机的 CASEINCOMPLETE 提示。没有在本次改动中调整 CPU 调试模块。

## 复核

在工程根目录运行。第一组读取已有证据，最后一组重新仿真，需要 Icarus Verilog、Verilator、C/C++ 编译器及对应构建依赖。验证脚本不会下载开发板。

```bash
python3 -B tools/check_cw.py
python3 -B tools/check_sync_waves.py
python3 -B tools/check_drive_waves.py
python3 -B tools/audit_startup.py
python3 -B tools/test_history.py -v
python3 -B tools/test_startlog.py -v
python3 -B tools/startlog.py verification/uart_drive-crossover.log --csv crossover.csv
```

```bash
python3 -B tools/run_adc.py
python3 -B tools/run_model.py
python3 -B tools/plot_session.py
python3 -B tools/run_uart.py --with-long
python3 -B tools/run_uart.py --bad-vector
```

run_uart.py 也可用 `--only drive-crossover`、`--only drive-4130`、`--only drive-tuned` 分别重跑。新生成的结果在 sim/build 下。
