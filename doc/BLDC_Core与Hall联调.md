# Core 与 Hall 单时钟联调

2026-12-13。运行时 `clk_motor_i` 为 100 MHz，每个 PWM 完整周期固定 10,000 拍，即 100 μs。这里用仿真驱动器代替寄存器和邮箱的电机侧。尚未接入 18 MHz、ICB、PLIC、PLL 和板级引脚。

```text
配置、命令、独立 STOP ──→ bldc_core ──→ bldc_pwm_10khz ──→ hi_on_o / lo_on_o
                           ↑   ↓              ↑
Hall 引脚 ──→ bldc_hall ───┘   快照、IRQ      异步 Break
```

- [bldc_core.sv](../rtl/bldc_core.sv) 管理配置和命令结果、六步动作、故障、IRQ、快照。
- [bldc_hall.sv](../rtl/bldc_hall.sv) 负责三位输入同步、合法码检查和序号。当前不做 Hall 滤波。
- [bldc_pwm_10khz.sv](../rtl/bldc_pwm_10khz.sv) 复用现有计数器、比较、死区和关断逻辑。逻辑 1 表示请求导通，未做板级极性转换。
- [bldc_defs.svh](../rtl/bldc_defs.svh) 定义命令、结果和参数包宽度，在模块内包含。编译时将 `rtl/` 加入 include 搜索路径。

## 时序先查，功能随后

从 BLDC 根目录运行。Ubuntu 需要 Python 3、Icarus Verilog 和 vvp，Windows 可将 python3 换成 python。

```bash
# 默认检查已归档的 100 与 120 MHz 布线报告、源码哈希和实际约束，然后跑六组功能测试
python3 sim/run_core_checks.py

# 改过 RTL 或约束后指定实际 gw_sh，重新布局布线并检查，再做功能回归
python3 sim/run_core_checks.py --gw-sh /path/to/IDE/bin/gw_sh

# 只有仿真工具时可单独调试，输出会注明跳过 STA
python3 sim/run_core_checks.py --rtl-only

# 复核含探索档的已有时序报告，当前 125 MHz 未通过，预期返回非零
python3 syn/run_core_timing.py --mhz 100 110 120 125
```

[前置检查](../syn/run_core_timing.py)使用[独立测试夹具](../syn/bldc_core_timing_top.sv)。每档独立跑布局布线，检查目标时钟、8 条有效约束、分析端点、建立/保持违例、最小脉宽和实际报告。默认复查归档证据，源码或报告变化会失败。加 `--gw-sh` 才运行新布局布线，会更新对应档位的本地证据。Windows 使用英文临时路径。原始报告中的临时目录替换为 BUILD 后归档。

| 目标 | 约束周期 | 最差 setup | 最差 hold | setup / hold 违例端点 | 结果 |
|---|---:|---:|---:|---:|---|
| [100 MHz](../verification/core/timing/100/summary.json) | 10.000 ns | +0.055 ns | +0.175 ns | 0 / 0 | 通过 |
| [110 MHz](../verification/core/timing/110/summary.json) | 9.091 ns | +0.020 ns | +0.175 ns | 0 / 0 | 通过 |
| [120 MHz](../verification/core/timing/120/summary.json) | 8.333 ns | +0.011 ns | +0.175 ns | 0 / 0 | 通过 |
| [125 MHz](../verification/core/timing/125/summary.json) | 8.000 ns | −0.157 ns | +0.175 ns | 52 / 0 | 探索未通过 |

GW5A-LV25MG121NC1/I0，含串行激励和输出观测夹具共 936 Logic、551 Register。各档独立布局布线。120 MHz 建立时间仅余 11 ps。125 MHz 最差路径从 PWM 计数余数寄存器到配置生效结果寄存器，后续如要提高频率可先缩短末拍判定和配置握手路径。接入实际系统后必须重新检查。约束保留建立 0.2 ns、保持 0.1 ns 不确定度，只对夹具外部复位设置例外。异步输入实际延迟、恢复/移除、亚稳态、总线 CDC 和真实功率输出均需后续验证。夹具禁止用于上板驱动。

[仿真汇总](../verification/core/sim/summary.json)包含 Hall、Core 100 MHz、Core 8 ns 拍数测试、DT_W=8、PWM 配置回归和 58 帧 PWM 回归。8 ns 的零延迟 RTL 测试只验证拍数和协议，10,000 拍此时是 80 μs，载波将是 12.5 kHz。它不能证明 125 MHz 的物理时序。

## 输入仲裁和恢复

见 [PWM 输入矩阵](BLDC_PWM输入冲突矩阵.md)。Core 对外部 STOP 下的命令返回 ABORTED。清故障时同时判断自身 Break 释放状态与 PWM 的 `release_done_o`，分别未满足时返回 FAULT_ACTIVE 或 NOT_READY。清锁与配置握手分开，避免把帧末比较器串入清锁路径。底层只采新的 CLEAR 沿，收到 OK 后仍需独立 START。

合法 SET_PHASE 的接受沿只向发生变化的桥臂送 `00`，撤销即将到期的旧目标。新动作从下一拍读取相应帧的比较值，再等完整死区。不变的相保持驱动历史。测试还覆盖帧末占空比 100%→0% 与 UV→VW 同拍，有外部 STOP 时两笔均中止，保留原参数。

## 参数包与握手

固定 10 kHz 版本的配置低位起依次为 K、U、V、W、dead、align、预留 16 位、sync_rect、mask。总宽 `91 + DT_W`，默认 103 bit。未来连接 `bldc_cdc` 时显式设 `.CFG_W(91+DT_W)`，同步更新寄存器和测试驱动的打包。旧 CDC 默认 122 bit 和 PSC/ARR 测试保持原样，不能将旧数据直接截位。

| DT_W=12 时的位置 | 含义 |
|---|---|
| 12:0 | K=2500…5000，等效计数频率 K×20 kHz |
| 29:13、46:30、63:47 | U、V、W 各 17 bit。左右对齐上限 2K，中心对齐上限 K |
| 75:64 | 死区，以电机时钟拍为单位 |
| 77:76 | 左 0、右 1、中心 2 |
| 93:78 | 预留，发送端填 0，Core 忽略，其他字段位置保持不变 |
| 94 | 同步续流 |
| 102:95 | 合法码掩码，bit[Hall] 有效。0 拒绝配置 |

- 上游在 valid 与 ready 同为 1 的上升沿交付一笔，随后撤 valid。配置数据须保持到 done，在未来邮箱中还要保持到握手回收。Core 只寄存待处理标志，未复制完整配置。
- 先校验电机域条件，下一拍起向 PWM 发有效请求。若接受沿恰逢周期结束，本笔最早在下个完整周期边界生效。停机不等待边界。运行时只允许修改 K 和三个 CCR。PWM 执行后给出结果，仅在成功且合法码掩码变化时重启 Hall 采集。
- 配置、命令、快照均用独立的 done 脉冲，结果保持至下一次本通道的完成。停机时同时收到配置与 START，START 返回 BUSY。启动前需确认配置成功并重新预置相位。底层 PWM 直接接收同拍输入的独立能力仍保留。
- STOP 立即关闭输出并优先于命令，采样沿清死区目标和相位，ack 保持到请求撤销。未生效配置返回 ABORTED，已生效的保留真实结果。未来 B 域须等在途事务回收后再撤 STOP。复位或 safe_async_ni 拉低会清空事务，恢复后重新初始化。
- 快照按[信号表第 2.3 节](BLDC_信号与时钟域表.md)采集请求沿之前的 48 位状态。寄存器读两字和跨域保持留给下一阶段。

## 启动、换相与保护

1. 释放复位，等 PWM 内部释放完成。发 CLEAR_FAULT，参数 bit0 为 1，使 PWM 允许后续配置。仍有故障时必须先处理故障来源。
2. 提交完整配置并等待 OK。等待快照的 sample_valid、code_valid 都为 1。
3. 固件根据实测表选择动作，SET_PHASE 参数为 `{7'b0, seq[15:0], hall[2:0], action[5:0]}`。只接受 PWM 相、下管回流相、全关相各一个。动作低两位是 U，其次 V、W。这里没有固化电机相序。
4. 发送 START。预置后若 Hall 发生变化，旧动作失效，重新取快照并设置动作。运行时 SET_PHASE 在通过校验后整体锁存，后续由死区逻辑采样，不等 PWM 零点。
5. SET_IRQ_MASK 控制中断引出，CLEAR_IRQ 按位清除，新事件优先。bit0…6 依次为周期、Hall 更新、Break、Hall 非法或换相超时、软件故障、异常双导通、过期换相拒绝。重复事件可合并。外部 Break 直接关断，恢复后需清故障、重新预置动作和显式 START。

Hall 各位两级同步。首次采样和同步后每次码值改变都会递增 16 bit 序号，码值、合法性和序号先寄存，下一拍一起发布。发布沿的 SET_PHASE 对照新码和新序号。合法跳变的顺序诊断交给固件。

**当前没有抗毛刺能力。** 两级同步无法保证三位同时变化时采到一致的码。即使一个非法码只在同步输出中出现一拍，运行时也会锁存故障。单拍样本测试验证该行为。滤波需求和方案留待单独评审。

运行中合法变化后允许旧动作短暂保持。必须在 PHASE_TIMEOUT_TICKS 到期沿之前提交与最新样本匹配的动作，第二次变化不延长时限。到期沿故障优先，故障 bit1 同时表示非法 Hall 或换相超时。该计时器只限制等待新动作的时间，不检测静止或堵转。

当前 MIN_DEAD_TICKS=1、PHASE_TIMEOUT_TICKS=10000 仅用于独立验证。测试平台另用 3 和 32 检查边界。实机需确认死区下限、占空比和最小脉宽、固件最坏响应时间、Hall 相序、故障来源和极性，不能直接采用测试值。跨域前还需在总线侧限制未完成配置期间的 START，处理 STOP 回收和序号回绕。
