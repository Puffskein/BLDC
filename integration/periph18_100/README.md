# BLDC 第 5 阶段 | 18 MHz ICB 与 100 MHz 电机控制器

本目录可以独立仿真。它保留 K 控制的 10 kHz PWM，增加了 18 MHz 寄存器、103 位配置、35 位命令、82 位快照、STOP 握手与返回 E203 的 IRQ。E203 联调使用原工程的副本。第 4 阶段和原始 SoC 目录保持原样。

[查看六段实测波形](verification/waves.html) · [验收报告](doc/report.md) · [寄存器与 CDC](doc/registers.md) · [Core 与快照位段](doc/core.md)

```text
E203 PPI / O13  0x10040000                    100 MHz
      │                                        Hall / Break
      ▼                                            │
 bldc_regs (18 MHz) ── CFG / CMD / STOP ──────────► bldc_core
      │             ◄─ 应答、SNAP 数据 ────────────┤    │
      │                 bldc_cdc                   │    └─ hi_on / lo_on
      └─ STATUS.IRQ ◄── u_irq_cdc ◄────────────────┘
              └────────► E203 PLIC 40
```

## 复跑

从解压后的 `periph18_100` 目录执行。需要 Python 3、Icarus Verilog 和 vvp。约束模板自检另用 Python 自带的 tkinter。Windows 本次使用 Python 3.10.9 和 Icarus 12.0 开发版。Ubuntu 可用 `sudo apt install python3 python3-tk iverilog` 安装依赖，并将下面的 `python` 换为 `python3`。本次实跑平台为 Windows。

### 只有 ZIP

```sh
python -B -X utf8 sim/run.py --waves --out rerun
python -B -X utf8 tools/waves.py --dir rerun
python -B -X utf8 sim/check_constraints.py
```

应看到 `STAGE 5 PASS: peripheral cases=11, O13+PLIC=skipped` 和 `CONSTRAINT TEMPLATE PASS`。打开 `rerun/waves.html`。只验功能可省略 `--waves` 和第二条命令。约束模板自检结果写入 `verification/cdc`。

### 已有本项目的 E203 基线

目录按 `BLDC/integration/periph18_100` 和 `BLDC/soc/e203` 放置时执行以下命令。其他位置将 `--soc` 参数改为本地同一版 SoC 的路径。

```sh
python -B -X utf8 sim/run.py --soc ../../soc/e203 --waves --out rerun_soc
python -B -X utf8 tools/waves.py --dir rerun_soc
```

完成标志为 `STAGE 5 PASS: peripheral cases=11, O13+PLIC=PASS`。查看 `rerun_soc/o13_plic.log` 和 `rerun_soc/summary.json`。脚本在临时目录生成集成副本。ZIP 中保留生成器和源文件哈希，未重复打包 E203。

如需保留生成后的 E203 连接源码，单独运行下面的命令。输出路径必须是新目录或空目录。

```sh
python -B -X utf8 tools/prepare_soc.py --soc ../../soc/e203 --out ../soc_stage5 --check
```

生成的 `sources.f` 用于仿真。板顶逻辑输出由 `BOARD_OUTPUT_ALLOWED=0` 锁住。没有生成上板文件。

## 源码入口

- [bldc_icb.sv](rtl/bldc_icb.sv) 是单外设顶层，[files.f](rtl/files.f) 为编译清单。使用本目录的整套 RTL，避免再引入上一阶段同名模块。
- [bldc_regs.sv](rtl/bldc_regs.sv) 管理 ICB 应答、影子参数、冻结值和返回结果。[bldc_cdc.sv](rtl/bldc_cdc.sv) 连接三个[四相握手通道](rtl/bldc_cdc_mailbox.sv)、独立 STOP 和复位通路。
- [bldc_core.sv](rtl/bldc_core.sv) 保留 100 MHz PWM、Hall、测速、换相许可和故障。IRQ 经顶层两级同步送回 18 MHz。
- [prepare_soc.py](tools/prepare_soc.py) 生成 O13、时钟和 PLIC 接线。[fix_plic.py](tools/fix_plic.py) 仅修正生成副本的 claim 取值。
- [综合脚本](tools/synth.py) 可用 `python -B tools/synth.py --gw-sh "Gowin安装目录/IDE/bin/gw_sh.exe"` 重跑独立综合，会重写 `verification/synthesis`。归档中的 gprj 和 Tcl 指向临时构建目录结构，复跑请使用脚本。
- [SHA256SUMS](SHA256SUMS) 记录打包时的校验值。Ubuntu 可在复跑之前使用 `sha256sum -c SHA256SUMS` 校验。默认不传 `--out` 时仿真覆盖同名归档结果，建议用新的输出目录。

下一步由 E203 执行固件走真实中断入口，测量读取快照到 SET_PHASE 返回的最坏延迟。板级布局布线、CDC 物理约束核对和实际电机验证留待后续。
