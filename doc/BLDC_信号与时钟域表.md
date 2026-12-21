# BLDC 基础版信号与时钟域表

> 2026-12-13 已实现 [Core 与 Hall 单时钟联调](BLDC_Core与Hall联调.md)。固定载波使用 K，默认传输包为 103 bit。下文保留通用 PSC/ARR 接口和总线侧设计。两套配置包需按目标模块分别连接。

版本：V0.3总体基线，含V0.4 CDC与V0.5 timer/PWM增量。更新日期：2026-12-10。**采用固件六步换相、三份配置、单在途无FIFO**。

本表记录总体连接与时序契约，不是完整已实现网表。已交付[V0.4独立CDC](BLDC_CDC协议与验证.md)及[V0.5 timer/PWM](BLDC_timer测试报告.md)，包括真实CDC消费者局部联动。已确定规则D01~D22、待确认项T01~T12及端口全集以[模块接口表](BLDC_模块接口表.md)为准；选择理由见[方案与取舍表](BLDC_方案与取舍表.md)，任务进度见[执行清单](BLDC_基础版执行清单.md)。

## 1. 时钟与复位分配

| 域 | 频率 | 归属 | 约束/注意事项 |
|---|---|---|---|
| REF | 50 MHz | 板级晶振、PLL输入、锁定资格检查 | 不使用未锁定输出测量锁定资格时间 |
| B | 18 MHz | ICB、bldc_regs、CDC总线侧、SoC接收中断接口 | 沿用现有SoC的实际时钟门控/唤醒结构 |
| M | 100 MHz | core、timer、pwm、deadtime×3、hall、break管理、irq、CDC电机侧 | 不因E203执行WFI而停钟 |
| RTC/AON | 既有18 MHz/512派生域 | 现有慢时钟功能 | 不用于PWM/死区/Break计时；保留原约束 |
| A | 外部异步输入/安全控制 | Hall、Break、复位/失锁禁止 | 同步、滤波或专用安全路径，分别设计 |

PWM 载波目标为 10 kHz，count_step 是 100 MHz 域的计数使能。PSC 只改变计数步进频率。18/100 MHz 同源 PLL 需要正确的生成时钟约束；跨域握手和冻结数据按实际端点约束。[参数和采样计划](BLDC_100MHz与10kHz_PWM及采样计划.md)

V0.4通信实现将`rst_bus_ni & rst_motor_ni & safe_async_ni`作为整个BLDC复位源，再分别同步释放为`rst_bus_link_no/rst_motor_link_no`；数据所有者也必须用这对复位。双方交换释放状态后才link_up。`safe_async_ni=0`还必须覆盖最终功率输出许可，不能依赖已停止的M时钟。通信复位测试已过，最终输出/PLL安全联动仍属T12。

## 2. 总线到电机域的通路

各字段宽度参照模块接口表；CFG_W=110+DT_W，默认122；SNAP_W=48，当前35位有效状态，其余固定0。valid、ready、done、req、ack均为1 bit。

| ID | 信号/通道 | 产生→接收 | 源/目的域 | 方式及含义 |
|---|---|---|---|---|
| S01 | ICB命令/响应 | perips↔regs | B↔B | 32bit地址/数据、4bit字节掩码；背压时保持响应 |
| S02 | cfg_valid/ready/data[CFG_W-1:0] | regs→cdc→core | B→M | B域冻结整组配置，保持至完成回收；M域活动字段统一装入，不额外建第四份全量包 |
| S03 | cfg_done/result[3:0] | core→cdc→regs | M→B | 已生效或明确失败；B域关联本次提交序号，不在快照重复传序号 |
| S04 | cmd_valid/ready/opcode[2:0]/arg[31:0] | regs→cdc→core | B→M | START、SET_PHASE、W1C清除/屏蔽等；单在途，无FIFO |
| S05 | cmd_done/result[3:0] | core→cdc→regs | M→B | 执行完成或拒绝；接受不等于已运行 |
| S06 | stop_req/stop_ack | regs↔cdc↔core | B↔M | 独立保持请求，优先于普通事务，完成后握手回零 |
| S07 | snap_valid/ready | regs→cdc→core | B→M | 请求同一时刻的状态快照 |
| S08 | snap_done/data[47:0] | core→cdc→regs | M→B | M域整组锁存且保持到返回完成；只传最小运行状态，见2.3 |
| S09 | irq_motor→irq | irq→同步通路→PLIC | M→SoC接收域 | 挂起电平同步；核对已有IRQ同步及WFI唤醒时钟，不盲目重复同步 |

CDC两侧端口按s_/m_前缀区分；完整展开规则在模块接口表4.3。done脉冲只在本域出现，跨域内部需握手/事件转换。配置和普通命令各自单在途，不使用FIFO；T07只剩忙拒绝状态的寄存器编码与验证，不再评估是否增加队列。

### 2.1 配置提交的时间语义

```text
B: 写影子 → COMMIT接收，复制到冻结邮箱，ACCEPT_SEQ加1 → busy
              影子仍可编辑下一组       ↓ CDC（邮箱一直保持）
M: 接收/检查 → 等待完整周期零点 → cfg_apply → 返回结果
                                                   ↓ CDC
B: 保存DONE_SEQ/RESULT；OK才更新APPLIED_SEQ → 完成回收并释放邮箱
```

- ICB写应答不等待PWM周期；BUSY、操作结果和总线访问错误分别表达。
- COMMIT忙时拒绝，不分配序号、不覆盖邮箱、不自动排队；用独立CFG_REJECT记录，不能污染当前提交的完成结果。
- 冻结配置从B侧接收到M侧接收后仍须保持，直到执行完成及CDC回收；不能按普通valid/ready契约在接收后立即改数据。
- CFG_ACCEPT_SEQ、CFG_DONE_SEQ、CFG_APPLIED_SEQ各16 bit，均在B域；首个接受号为1，模65536回绕。CFG_APPLIED_VALID区分复位与成功生效；不建立结果历史FIFO。
- 运行中只改变PSC/ARR/CCR；停机专用字段发生变化则明确拒绝。
- 停机状态无周期边界，仍能应用合法配置；禁止等待永远不会来的零点。
- cfg_apply同拍装入各模块拥有的字段，不能出现三相新旧参数混用。
- 同拍遇到STOP/Break时不继续提交并启用输出；具体取消结果按T08实施。
- 数据邮箱保持到完整握手结束，对数据稳定时间、同步控制及布线路径做约束；不用“多位各同步两拍”代替协议。
- 完成应答只关联唯一在途提交；复位恢复必须排除旧应答。B域APPLIED_SEQ比M域实际生效晚一个回传过程，不能当作Hall快照同一时刻的状态。
- V0.4的s_done只在req/ack回零后发出；M域结果从m_done保持到下一次目的接收。任一侧复位清空整个BLDC通信和数据所有者，复位中不保证返回旧ABORTED，应重新初始化。

### 2.2 独立STOP与旧事务回收（T08建议）

1. B域接受STOP后保持stop_req=1，阻止新的START、SET_PHASE和COMMIT进入；清状态/查询按明确规则处理。
2. M域收到请求，先撤输出许可，随后清死区等待、动作有效标志、计数/分频相位，保持停止。
3. M域在停止期间对旧在途配置/控制命令返回ABORTED，而不是遗留给以后执行。
4. M域内部安全后置stop_ack；B域还须等旧配置/命令完成回收，才撤stop_req。
5. M域看到stop_req撤销后撤stop_ack；B域确认握手回零和邮箱空闲，才报告STOP完成并重新允许新START。

此流程防止旧START跨域较慢、在STOP之后才到达而重新开机。不能仅清空toggle/valid而不通知另一侧，否则可能丢完成或制造假请求。Break置位不等待此流程，但故障解除后的恢复也必须回收旧事务，禁止自动重启。

### 2.3 精简快照与状态清除

| CPU读取字 | 48 bit包内位置 | 内容 |
|---|---|---|
| SNAP0 | [31:0] | [15:0]Hall序号、[18:16]Hall码、[19]sample_valid、[20]code_valid、[21]run、[22]phase_valid、[23]trip_status、[27:24]fault、[31:28]固定0 |
| SNAP1 | [47:32] | IRQ_PENDING[15:0]；CPU读数据高16位补0，不传输 |

当前IRQ只实现bit0~6，其余固定0，所以当前有效状态为28+7=35 bit。SNAP_W=48保留16 bit事件接口和两个32 bit读取字的布局，不为常量保留位建立可变存储。CNT、ARR、方向、实际输出、IRQ使能和重复配置序号不再送快照。

M域一次捕获，B域接收后保持到下一次快照完成。固件清旧SNAP_DONE，确认本次请求被接收，再等待新的SNAP_DONE并读两字，中间不能发起新快照；复位后SNAP_VALID=0。trip_status是异步关断状态稳定到M域后的观察副本，关断本身不等快照。

W1C分两类：CFG_DONE/CFG_REJECT在B域本地清；IRQ_PENDING/FAULT经S04送M域清，S05返回执行结果。新事件/新完成优先于同拍清除，持续故障保持。清源状态不修改旧快照；要观察清除结果须重新取快照。所有W1C和控制触发均受字节掩码约束；零掩码无动作，未对齐访问报错且不进入命令/配置通路。

## 3. 电机域内部连接

> 当前固定 10 kHz 版本只接入 S14 的合法码掩码。S25 至 S27 使用同步后的样本，单拍变化也会发布。表内涉及 Hall 滤波或稳定判定的内容保留作待评审草案。

| ID | 信号 | 位宽 | 产生→使用 | 语义 |
|---|---|---|---|---|
| S10 | cfg_apply | 1 | core→timer/pwm/hall/deadtime | 沿前由pending、校验通过、update_slot决定，同沿整组装入；STOP取消 |
| S11 | psc/arr/align_next | 16/16/2 | core→timer | 新计时参数 |
| S12 | ccr_u/v/w_next、sync_rect_next | 17×3/1 | core→pwm | 新比较值和停机配置的调制策略 |
| S13 | dead_ticks_next | DT_W | core→deadtime×3 | 三桥臂使用同一死区设置，各自有独立等待状态 |
| S14 | valid_mask_next | 8 | core→hall | 有效码集合 |
| S15 | run、stop | 各1 | core→timer/pwm/输出控制 | run为状态；stop优先取消装入并关闭PWM请求，core撤run并等待显式新START |
| S16 | count/count_down/count_step | 16/1/1 | timer→pwm/验证 | count_step为沿前组合使能，不是时钟；计数/方向不再送快照 |
| S17 | arr_active/align_active | 16/2 | timer→pwm/验证 | 唯一活动字段所有者是timer，不送快照 |
| S18 | period_evt/update_slot | 各1 | timer→irq/core | period_evt是沿后旧周期完成通知；update_slot为沿前许可，停机可持续1；运行不因CNT停留0而重复 |
| S19 | phase_cmd/phase_valid | 6/1 | core→pwm/START检查 | 固件命令经校验后的完整三相动作，不是硬件查表结果 |
| S20 | pwm_raw | 3 | pwm→验证/可选观测 | 三相比较结果 |
| S21 | hi_req/lo_req | 各3 | pwm→deadtime U/V/W | bit0 U、bit1 V、bit2 W；每相11非法 |
| S22 | hi_drive/lo_drive | 各3 | deadtime×3→core许可 | 尚未做板级极性翻转 |
| S23 | idle[2:0]/bad_req[2:0] | 各3 | deadtime×3→core/break | 全部idle用于STOP完成；非法请求汇总保护 |
| S24 | kill | 1 | core安全状态→deadtime×3 | 清除旧输出/旧等待；即时关断另由最终许可覆盖 |
| S25 | hall_state/sample_valid/code_valid | 3/1/1 | hall→core/break/快照 | 同步采样与编码合法分开 |
| S26 | hall_update_evt/hall_seq | 1/16 | hall→irq/core/快照 | 固件通知及SET_PHASE关联信息 |
| S27 | hall_invalid | 1 | hall→break | 同步样本不在合法集合时置位，运行中单拍非法也触发保护 |
| S28 | sw_fault_set/fault_clear | 1/4 | core→break | 严重软件判定及清除请求 |
| S29 | fault_latched/fault_new_evt | 各4 | break→core/irq/快照 | 锁存原因及新故障事件 |
| S30 | trip/drive_allow | 各1 | break→core输出许可 | 专用异步置位关断已选；不依赖M时钟，受控释放，持续故障不可清除放行 |
| S31 | event_set/irq_enable/irq_clear | 各16 | core→irq | 置位优先清除；屏蔽只影响IRQ，不取消保护 |
| S32 | irq_pending/irq_motor | 16/1 | irq→快照/同步器 | 挂起保持；不是10 ns窄脉冲 |
| S33 | hi_on/lo_on | 各3 | core→board_io | 已有死区与输出许可的逻辑导通量 |

S10~S29、S31~S33的普通状态运算都在M域；S30包含专用异步置位保护，必须单独审查，不当成普通同步数据。

V0.5已实现timer/PWM消费者，新增pwm的run/stop输入；未改变任何CDC包布局、端口或保持协议。ARR=0、启动相位、中心端点、方向比较及同拍优先级见[逐拍规格](BLDC_timer逐拍规格.md)。period_evt最短周期可每拍为1，IRQ按每拍使能消费；不得只检测其上升沿。消费者使用rst_motor_link_no；局部CDC联动已测试，完整core仍待实现。

## 4. 固件换相的完整往返

```text
Hall引脚
 → 输入同步/稳定判定(M)
 → 更新Hall快照和序号、置挂起(M)
 → IRQ电平同步/PLIC/CPU(B相关域)
 → 固件读取最新一致快照、查表和顺序策略
 → SET_PHASE(动作+Hall码+Hall序号)(B)
 → 命令跨域(M)
 → 核对当前Hall和序号，接受或返回STALE_PHASE
 → 原子改变三相请求，不等零点
 → 死区和输出许可
 → 实际引脚
```

- 固件负责正反转表、顺序异常累计/连续计数和分状态有界容错，只留最近一次异常记录，不建大历史缓存。严重情况先走独立STOP，再记录/上报原因；外部Break不依赖此路径。
- 多次Hall变化可能合并成一个IRQ；必须读最新状态，不能只靠“中断次数+1”推进表。
- 固件需设计清中断与重新采样的顺序，例如先清已观察挂起再取最新快照；处理期间新事件仍应挂起。测试必须覆盖快照、清除、SET_PHASE应答附近到来的新Hall事件，不能因最后一次清除吞掉尚未处理的变化。
- 过期命令拒绝后固件重新读取最新状态。持续过期、连续异常或长时间未完成换相需有界处理，门限见T06/T09；不能无限重试并沿用旧动作。
- 16 bit Hall序号会回绕。必须限制命令最长寿命/未响应时长，不能把序号相等视作任意长时间内的绝对证明。
- 测量时间戳：外部Hall变化、稳定事件、IRQ进入、SET_PHASE接收、动作改变、桥臂实际边沿。总延迟包含滤波、同步、CPU/总线及死区，不能用100 MHz周期代替总延迟。
- 停机预置动作后，START也重新核对Hall关联；若期间转子变化，重新准备动作。

## 5. 引脚、关断与板级极性

| ID | 信号 | 位宽 | 来源→目的 | 行为 |
|---|---|---|---|---|
| S34 | hall_async | 3 | 外部→hall同步器 | 每位同步后整组稳定判定；不直接用于换相 |
| S35 | break_pin→break_async | 1 | 独立管脚→board_io→break | 电平极性T04；置位不等CPU/零点/长消抖 |
| S36 | safe_async_n | 1 | 板级复位/PLL状态→core、break、board_io | 低时安全禁止；释放需各域同步及恢复条件 |
| S37 | hin_pin/lin_pin | 各3 | board_io→隔离/驱动链路 | 假定已确认链路同相时hin=hi_safe、lin=~lo_safe |

S38为B域本地状态组，不是新增引脚或CDC通道：`CFG_ACCEPT_SEQ/DONE_SEQ/APPLIED_SEQ`各16 bit及`CFG_APPLIED_VALID/BUSY/DONE/REJECT/RESULT`。它们由regs维护，具体宽度/属性见模块接口表3.3；软件告警计数保存在已有RAM，不新增硬件日志接口。

Break在M时钟停止时仍须能置位禁止，具体异步原语、输入最小脉宽和关断延迟按T04验证；解除必须等待时钟/复位恢复、同步确认和清故障，再接受新START。

| 逻辑hi_on | 逻辑lo_on | 驱动器HIN | 驱动器LIN | 解释 |
|---|---|---|---|---|
| 0 | 0 | 0 | 1 | 全关请求 |
| 1 | 0 | 1 | 1 | 上管请求 |
| 0 | 1 | 0 | 0 | 下管请求 |
| 1 | 1 | 禁止生成 | 禁止生成 | 内部双导通请求必须拦截 |

不能断言`!(HIN && LIN)`作为互斥测试：HIN=LIN=1恰好是合法上管请求。正确检查内部`!(hi_on && lo_on)`及驱动输入等效`!(HIN && !LIN)`，实际栅极还需考虑驱动延迟并测量。输出全关不代表电机电流瞬间归零，也不是主动电气制动。

## 6. 优先级与同拍竞争

| 场景 | 规定/建议 |
|---|---|
| 安全复位/失锁、Break、致命故障 | 首先禁止最终输出，不等普通状态机完成 |
| STOP与START/SET_PHASE同拍 | STOP优先，旧请求按T08取消；恢复需新操作 |
| 正常cfg_apply与有效SET_PHASE同拍 | 可同时接受完整参数和完整动作，不能丢事件或混用部分字段 |
| 新Hall事件与SET_PHASE校验同拍 | 按本次Hall状态/序号判定新旧，不以旧寄存器值误放行；命令OK只表示动作锁存，不代表死区已完成 |
| IRQ新事件与W1C同拍 | 新事件优先，保持挂起 |
| CFG完成或拒绝事件与本地W1C同拍 | 置位优先；新完成保留对应序号/结果，不被旧清除吞掉 |
| 故障仍有效与CLEAR_FAULT同拍 | 保持故障，不允许输出 |
| 死区等待中目标改变 | 重新判断目标/等待，不打开过期目标 |
| 解除trip或STOP | 不直接放行残留状态，重新START及安全初始化 |

## 7. 信号级验收入口

| 入口 | 必测内容 |
|---|---|
| 独立模块 | 握手背压、未对齐/字节掩码、计数边界、三相比较、死区互斥、Hall稳定与合法性分离 |
| 局部联动 | cfg_apply与更新边界、忙时改影子不改冻结包、无FIFO拒绝、序号回绕、W1C竞争、STOP回收、Break覆盖、引脚极性 |
| CDC | 时钟相位/频率比变化、数据保持到执行完成、48 bit两字快照一致、单域复位、无假应答 |
| 固件主机测试 | 实际换相表、状态机、序号校验、告警计数/有界容错、BUSY/ABORTED/STALE处理 |
| 短SoC测试 | Hall→IRQ→固件查表→SET_PHASE→六路输出，CPU休眠唤醒、最坏延迟 |
| 物理实现 | 100 MHz时序、生成时钟/CDC约束、复位释放、异步关断原语映射、M时钟停止时仍可关断 |
| 上板 | 六路极性、实际死区、全关、Hall映射、独立急停和受控恢复 |

V0.3相对V0.2把快照160 bit缩为48 bit，移除计数/活动参数等诊断回读；三份配置和序号归属明确，固定无FIFO、未对齐报错、W1C和专用异步关断。V0.4完成通信层独立仿真和源码/展开检查；V0.5补充timer/PWM回归、CDC局部联动及独立综合。完整core/SoC、物理CDC、布局布线和功率输出仍待验证，见[证据索引](../verification/README.md)。
