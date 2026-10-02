# Apple Emoji Switcher

在 Windows 上使用 Apple 风格 Emoji，可确认原生时先备份；无可信备份时也可确认后替换，恢复功能仅在备份有效时可用。面向 Windows 10/11 x64，中文界面、解压即用。

同时提供离线增强表情面板：按 **Win + .** 搜索、选择和输入 Emoji 18.0，支持中英文搜索、分类和最近使用。面板界面由 Kimi 设计，采用更紧凑的搜索、分类和表情网格；继续使用 Windows 自带的 WPF / WinForms。

## 表情效果对比

笑哭、大哭、可怜脸、爱心眼……如果你更喜欢 Apple 的表情风格，可以先看这一组实际渲染对比：

![Windows 与 Apple 的八组 Emoji 对比](docs/images/windows-vs-apple.png)

两行使用相同字符和字号，分别从 Windows 11 23H2 的原生 **Segoe UI Emoji** 与本项目固定版本的 **Apple Emoji** 字体渲染，没有重新绘制图案。Windows 版本、应用和字体引擎会影响实际显示；以上不代表所有 Windows 设备的外观。[图片来源与校验信息](docs/images/windows-vs-apple.json)

## 下载 v1.4.1 预览版

从 [GitHub Release](https://github.com/shilittle/AppleEmojiSwitcher/releases/tag/v1.4.1) 下载。安装包和单文件面板直接运行；ZIP 解压后使用。每个 EXE / ZIP 都提供对应的 `.sha256` 校验文件。

| 版本 | 适合的用途 | 启动 |
| --- | --- | --- |
| [离线安装包（内置 TTF）](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Offline-Setup-1.4.1.exe) | 内置 Apple Emoji TTF、Python、构建依赖及数据，准备资源无需下载 | 双击安装 EXE |
| [离线便携包](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Offline-1.4.1.zip) | 与离线安装包相同资源，解压即用 | `启动.vbs` |
| [单文件面板 EXE](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiPanel-1.4.1.exe) | 只使用离线表情面板，全部目录和预览已内置 | 双击 EXE |
| [GUI 运行包](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-1.4.1.zip) | 中文界面管理字体、补齐原生缺项、检查绘制效果，并包含增强面板 | `启动.vbs` |
| [CLI 极简版](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-CLI-1.4.1.zip) | 安装固定苹果原版字体及恢复；小于 64 KiB，不需要 Python | `aes.cmd` |
| [Panel 面板版](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Panel-1.4.1.zip) | 只使用离线表情搜索与输入，不改系统字体 | `表情面板.vbs` |

[完整源码包](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Source-1.4.1.zip) 单独提供，保留构建脚本、测试、固定数据和全部原始预览图。

离线安装包和离线便携包内置固定版本的 Apple Emoji TTF，以及 GUI 所需的全部资源；直接校验并读取包内文件，不下载字体。普通 GUI / CLI 轻量包仍按需下载。离线资源缺失或校验失败时会报错，不会转为联网下载。详见 [离线安装说明](docs/OFFLINE-INSTALLER.md)。面板的目录和预览直接内置于 EXE，约 10.2 MiB，使用时无需联网。完整变更见 [更新记录](CHANGELOG.md)。

## 不升级 Windows，使用最新表情面板

![表情面板](docs/images/panel-1.4.0.png)

1. 下载并双击 `AppleEmojiPanel-1.4.1.exe` 即可使用；也可以解压面板包，双击 `表情面板.vbs`。运行期间 Win + . 和 Win + ; 打开增强面板。
2. 需要每次登录自动启用时，勾选托盘菜单“登录时自动启动”。也可运行 `AppleEmojiPanel-1.4.1.exe enable`、`panel.cmd enable`，或在完整 GUI 中点击“启用面板增强”。无需管理员权限或重启。
3. 在目标输入框中按 Win + .，搜索表情，点击或按 Enter 输入。支持中文、英文、码位、分类及最新 Emoji 筛选。
4. 托盘菜单可退出或打开 Windows 原生面板。`panel.cmd disable` 停用并取消登录启动；`panel.cmd uninstall` 删除面板组件，保留字体与恢复备份。

面板包含 Unicode Emoji 18.0 的 **3,963 个完整序列**，其中 19 项为 18.0 新增。离线预览采用 Apple 优先、Noto 补齐；点击输入标准 Unicode 字符。目标应用的字体决定正文外观，因此旧字体仍可能显示缺字或拆开的组合。面板预览不会替目标应用升级字体。

这是独立增强面板，未修改 Windows 原生面板的内部目录。剪贴板历史、GIF 和颜文字可从保留的原生面板入口使用。向管理员应用输入可能被 Windows 阻止，此时可手动点击“复制”。详见 [面板使用说明](docs/PANEL.md) 和 [验证记录](docs/PANEL-VALIDATION.md)。

## GUI 使用

1. 双击离线安装包，安装后从开始菜单打开 Apple Emoji Switcher；也可解压 GUI 或离线便携包，双击 `启动.vbs`。
2. 点击“一键替换”。存在有效原生基线时执行字体构建与实际绘制检查；当前字体已被修改或无法确认原始状态时，阅读并确认警告后直接安装 Apple 原版字体。
3. 在 UAC 提示中允许管理员操作；界面显示“待重启”后，保存工作并重启电脑。
4. 重启后重新打开工具验证显示，并用随包的 `应用显示验收.html` 在 Edge、记事本和 Win＋句号输入后的正文中核对效果。

工具不会自动重启。重启前可点击“取消待重启操作”；已经替换且原始备份校验有效时可点击“恢复原生”，然后再次重启。恢复流程使用本机备份，可离线执行。没有有效备份时按钮禁用，并明确提示无法由本程序恢复 Windows 原始字体。

普通 GUI 与 CLI 共用约 245 MiB 的字体缓存；离线版直接使用安装目录中的 TTF，不再复制一份字体缓存。缓存位于 `%LOCALAPPDATA%\AppleEmojiSwitcher\cache`，原始备份和事务资料位于 `%ProgramData%\AppleEmojiSwitcher`。工具不修改全局 Python、PATH 或系统代理。

CLI 能恢复 GUI 已安装的字体，重复安装不会替换现有模式。存在有效备份时，切换完整／极简模式须先恢复原生并重启；没有有效备份时无法由本程序完成恢复步骤。

当前字体被其他工具修改、原始状态无法确认或原始备份损坏时，“一键替换”仍可用。确认警告后跳过原始备份，状态记录为 `BackupSkipped` / `NoTrustedOriginalBackup`；不会覆盖已有备份，也不会把修改过的字体冒充原始备份。可确认原生时仍先尝试备份；若创建失败，仅在用户已确认允许跳过且事务能安全继续时替换。

没有可信原生输入时，GUI 与 CLI 一样直接使用校验过的 Apple 原版字体，不进行原生补齐。待重启操作仍可取消。字体资源校验、管理员权限、事务目录保护、权限回退和日志继续保留。

## 兼容性说明

GUI 使用 Apple 优先规则，补齐本机原生支持的缺项，检查 Unicode Emoji 17.0 的肤色、国旗、键帽、性别和 ZWJ 组合。CLI 直接使用上游原版字体，不进行这些加工。

本机对英格兰、苏格兰、威尔士三面地区旗存在 Windows 布局差异，可能显示为黑旗。该局部差异只产生警告，默认不阻止替换。待安装字体损坏、资源校验失败或事务无法安全回退时仍会停止。单纯缺少可信原始备份不再阻止经确认的替换。

应用自己附带的表情图片不受系统字体替换影响；不同应用的字体引擎也可能造成显示差异。详细数字、证据和限制见 [VALIDATION.md](VALIDATION.md)，固定来源见 [SOURCES.md](SOURCES.md)，第三方组件说明见 [THIRD_PARTY.md](THIRD_PARTY.md)。

## 目录

- `AppleEmojiSwitcher.ps1`、`启动.vbs`：GUI 入口；`aes.cmd`：CLI 入口
- `builder`、`lib`、`native`：字体构建、系统事务和 Windows 渲染代码
- `tests`：自动化测试
- `docs`：公开验证摘要
- `scripts/build-picker.py`：增量构建单文件面板；详细步骤见 [面板构建说明](docs/PANEL-BUILD.md)
- `scripts/build-installer.py`：生成内置字体和全部资源的离线安装 EXE；构建参数见 [离线安装说明](docs/OFFLINE-INSTALLER.md)
- `scripts/package.py`：运行 `python scripts/package.py --variant all` 生成 EXE、GUI / CLI / Panel 运行包、完整源码包及 SHA-256
- `scripts/generate-readme-comparison.py`：从指定字体生成 README 对比图，不修改系统字体

本工具只面向 Windows 10/11 x64。ZIP 运行包请保留目录结构；单文件面板可独立移动。修改系统字体前请保存未完成的工作。
