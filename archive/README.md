# E203 原始备份

原始 tar.gz 仅在本地保留。此目录公开文件清单和压缩包摘要。下文的备份检查和解压操作需要先在本目录放入校验一致的原件。

`e203_wfi_original_20261212.tar.gz` 是开始裁剪前的完整快照，共 306 个文件，包含当时的源码、实验四测试与已有编译产物。备份与原目录逐文件 SHA-256 核对一致。

来源：`exp/experiment4_e203_led4/extensions/board_download_20261207/e203_button_irq_wfi/`。

- 同名 `.sha256` 校验整个压缩包。
- `.manifest.json` 保存来源和全部文件哈希。
- 解压得到 `e203_button_irq_wfi/`；只用于恢复实验四原版，不能覆盖正在开发的 BLDC 副本。
- 当前工作副本在 [soc/e203](../soc/e203/README.md)，两者互相独立，没有目录链接或自动同步。

在 BLDC 根目录执行 `python3 tools/check_soc_copy.py` 可核对备份，并在原目录存在时验证它没有被修改。
