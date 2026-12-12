# CDC 约束接入说明

`bldc_cdc_constraints.tcl`是需绑定真实综合网表的约束模板。V0.5已实现timer/PWM活动字段并完成独立综合，但仍缺完整BLDC顶层、regs/core、PLL及全部跨域端点映射，**不能直接宣称布局布线时序通过**。独立timer的10 ns时钟意图文件在`syn/timer.sdc`，两者不互相替代。

1. 在板级SDC中保留50 MHz参考时钟，按实际PLL定义18 MHz和100 MHz生成时钟。不要把这两个时钟无条件设为异步组。
2. 综合后列出CDC的10条单bit控制路径，填写`bldc_sync_pairs`。每项是源寄存器Q到目标同步器**第一级D**，不得包含第二级D；核对Gowin实际寄存器/管脚名。
3. 填写5组`bldc_bundle_paths`：配置、命令、配置结果、命令结果、快照。明确源冻结寄存器Q和所有目的消费寄存器D。常量位会被优化，不按48个FF硬找快照；配置死区字段有多个消费者，不能漏掉。
4. 首版建议B→M最大延迟10 ns、M→B 55.556 ns；它们低于两级控制同步留出的接收窗口。仍须在详细报告中核对数据路径、时钟延迟、setup及不确定度，不能仅看一个总WNS。
5. 检查完映射才置`BLDC_CDC_MAP_REVIEWED=1`并source模板。缺映射、空匹配或数量不符会报错。
6. 第一级→第二级必须保留本地setup/hold检查，检查同步器未被合并/移位寄存器化、没有第一级功能扇出，并核对布局距离。`ASYNC_REG/syn_preserve`只是RTL提示，是否被Gowin采纳以网表为准。
7. 复位与Break另审：异步置位路径、同步释放、恢复/移除、输入最小脉宽和输出关断延迟。当前模板没有将它们一概排除。

独立模块测试使用外部B/M测试时钟，不代表真实PLL配置。频率反转测试证明握手功能不依赖快慢关系，**不代表当前固定的物理延迟预算可以用于任意时钟频率**。

约束语法依据：[Gowin SUG940](https://cdn.gowinsemi.com.cn/SUG940E.pdf)。当前不使用该文档语法中未列出的`-datapath_only`选项；实际安装版本仍须执行并检查报告。

可选的模板语法检查：`python3 sim/check_cdc_constraints.py`（在BLDC根目录，需tkinter，Ubuntu包为`python3-tk`）。它用模拟get_pins检查Tcl执行及缺映射/空匹配报错，不加载真实综合网表，不是STA。
