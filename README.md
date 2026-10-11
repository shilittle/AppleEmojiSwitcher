# Apple Emoji Switcher

在 Windows 上使用 Apple 风格 Emoji，可确认原生时先备份；无可信备份时也可确认后替换，恢复功能仅在备份有效时可用。面向 Windows 10/11 x64，中文界面，提供离线安装包与便携版本。

同时提供离线增强表情面板：按 **Win + .** 搜索、选择和输入 Emoji 18.0，支持中英文搜索、分类和最近使用。字体管理与面板均已更新界面，继续使用 Windows 自带的 WPF / WinForms。

## 表情效果对比

笑哭、大哭、可怜脸、爱心眼……如果你更喜欢 Apple 的表情风格，可以先看这一组实际渲染对比：

![Windows 与 Apple 的八组 Emoji 对比](docs/images/windows-vs-apple.png)

两行使用相同字符和字号，分别从 Windows 11 23H2 的原生 **Segoe UI Emoji** 与本项目固定版本的 **Apple Emoji** 字体渲染，没有重新绘制图案。Windows 版本、应用和字体引擎会影响实际显示；以上不代表所有 Windows 设备的外观。[图片来源与校验信息](docs/images/windows-vs-apple.json)

## 下载 v1.4.1 预览版

普通用户推荐下载 [**离线安装包（182.10 MiB）**](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Offline-Setup-1.4.1.exe)。需要便携使用时选择离线 ZIP；只需要表情搜索与输入时选择独立面板 EXE。全部资源见 [v1.4.1 Release](https://github.com/shilittle/AppleEmojiSwitcher/releases/tag/v1.4.1)。

**v1.4.1 仍为预览版。** 已完成隔离安装、升级、卸载及资源校验测试；本轮尚未执行真实系统字体替换和重启验收。详细验证范围见 Release 发布说明。

| 下载文件 | 体积 | 适合的用途 | 启动 | SHA-256 |
| --- | --- | --- | --- | --- |
| **推荐：离线安装包**<br>[`AppleEmojiSwitcher-Offline-Setup-1.4.1.exe`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Offline-Setup-1.4.1.exe) | 182.10 MiB | 普通用户一键安装；内置固定字体、Python、构建依赖和 Unicode 数据 | 双击 EXE，安装后打开 Apple Emoji Switcher | [`AppleEmojiSwitcher-Offline-Setup-1.4.1.exe.sha256`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Offline-Setup-1.4.1.exe.sha256) |
| 离线便携版<br>[`AppleEmojiSwitcher-Offline-1.4.1.zip`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Offline-1.4.1.zip) | 260.89 MiB | 与离线安装包使用同一套资源；保留解压目录即可便携使用 | 解压后双击 `启动.vbs` | [`AppleEmojiSwitcher-Offline-1.4.1.zip.sha256`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Offline-1.4.1.zip.sha256) |
| 轻量 GUI 版<br>[`AppleEmojiSwitcher-1.4.1.zip`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-1.4.1.zip) | 10.05 MiB | 中文界面管理字体、原生补齐、绘制检查及增强面板；首次准备字体/构建资源需联网 | 解压后双击 `启动.vbs` | [`AppleEmojiSwitcher-1.4.1.zip.sha256`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-1.4.1.zip.sha256) |
| CLI 极简版<br>[`AppleEmojiSwitcher-CLI-1.4.1.zip`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-CLI-1.4.1.zip) | 0.05 MiB（47.00 KiB） | 安装固定 Apple 原版字体及恢复；不需要 Python，首次准备字体需联网 | 解压后运行 `aes.cmd` | [`AppleEmojiSwitcher-CLI-1.4.1.zip.sha256`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-CLI-1.4.1.zip.sha256) |
| 独立表情面板 EXE<br>[`AppleEmojiPanel-1.4.1.exe`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiPanel-1.4.1.exe) | 10.17 MiB | 只使用离线表情搜索与输入，无需 Python，不改系统字体 | 直接双击 EXE | [`AppleEmojiPanel-1.4.1.exe.sha256`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiPanel-1.4.1.exe.sha256) |
| Panel 面板 ZIP<br>[`AppleEmojiSwitcher-Panel-1.4.1.zip`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Panel-1.4.1.zip) | 9.44 MiB | 离线表情面板的解压版本，不改系统字体 | 解压后双击 `表情面板.vbs` | [`AppleEmojiSwitcher-Panel-1.4.1.zip.sha256`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Panel-1.4.1.zip.sha256) |
| 完整源码 ZIP<br>[`AppleEmojiSwitcher-Source-1.4.1.zip`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Source-1.4.1.zip) | 28.45 MiB | 开发、审查与重新构建；不含运行二进制和离线资源缓存 | 按源码内构建说明生成运行包 | [`AppleEmojiSwitcher-Source-1.4.1.zip.sha256`](https://github.com/shilittle/AppleEmojiSwitcher/releases/download/v1.4.1/AppleEmojiSwitcher-Source-1.4.1.zip.sha256) |

体积按 Release 实际字节数换算（1 MiB = 1,048,576 字节），显示到小数点后两位。七项下载各有同名 `.sha256` 文件；下载所选文件及其校验文件后，可在 PowerShell 中计算哈希并与校验文件中的值比较，例如：

```powershell
Get-FileHash .\AppleEmojiSwitcher-Offline-Setup-1.4.1.exe -Algorithm SHA256
Get-Content .\AppleEmojiSwitcher-Offline-Setup-1.4.1.exe.sha256
```

离线安装包和离线 ZIP 已包含固定版本 Apple Emoji TTF、私有 Python、三个构建依赖和四份 Unicode 数据，安装与首次资源准备可断网完成。GUI / CLI 校验并直接读取包内字体，不再下载或额外复制字体缓存；包内资源缺失或损坏时会报错，不自动回退到网络下载。轻量 GUI / CLI 包不内置字体，首次准备时按固定来源联网下载；轻量 GUI 执行原生补齐时还需准备私有 Python 和构建依赖。独立面板 EXE / Panel ZIP 已内置表情目录与预览资源，使用时无需联网。

完整变更见 [v1.4.1 更新记录](https://github.com/shilittle/AppleEmojiSwitcher/blob/v1.4.1/CHANGELOG.md)，安装细节见 [离线安装说明](https://github.com/shilittle/AppleEmojiSwitcher/blob/v1.4.1/docs/OFFLINE-INSTALLER.md)。

## 不升级 Windows，使用最新表情面板

1. 双击 `AppleEmojiPanel-1.4.1.exe` 即可使用；选择 Panel ZIP 时，解压后双击 `表情面板.vbs`。运行期间 Win + . 和 Win + ; 打开增强面板。
2. 需要每次登录自动启用时，右键托盘笑脸并勾选“登录时自动启动”；EXE 也可运行 `AppleEmojiPanel-1.4.1.exe enable`，ZIP 可运行 `panel.cmd enable`，或在完整 GUI 中点击“启用面板增强”。无需管理员权限或重启。
3. 在目标输入框中按 Win + .，搜索表情，点击或按 Enter 输入。支持中文、英文、码位、分类及最新 Emoji 筛选。
4. 托盘菜单可退出或打开 Windows 原生面板。ZIP 使用 `panel.cmd disable` 停用并取消登录启动，`panel.cmd uninstall` 删除面板组件；独立 EXE 使用 `AppleEmojiPanel-1.4.1.exe disable` / `uninstall`。这些操作保留字体与恢复备份。

面板包含 Unicode Emoji 18.0 的 **3,963 个完整序列**，其中 19 项为 18.0 新增。离线预览采用 Apple 优先、Noto 补齐；点击输入标准 Unicode 字符。目标应用的字体决定正文外观，因此旧字体仍可能显示缺字或拆开的组合。面板预览不会替目标应用升级字体。

这是独立增强面板，未修改 Windows 原生面板的内部目录。剪贴板历史、GIF 和颜文字可从保留的原生面板入口使用。向管理员应用输入可能被 Windows 阻止，此时可手动点击“复制”。详见 [v1.4.1 面板使用说明](https://github.com/shilittle/AppleEmojiSwitcher/blob/v1.4.1/docs/PANEL.md) 和 [验证记录](docs/PANEL-VALIDATION.md)。

## GUI 使用

1. 推荐双击 `AppleEmojiSwitcher-Offline-Setup-1.4.1.exe`，按向导安装后从完成页或开始菜单打开 Apple Emoji Switcher。默认安装到 `%LOCALAPPDATA%\Programs\AppleEmojiSwitcher`，桌面快捷方式可选。使用离线 ZIP 或轻量 GUI ZIP 时，完整解压并双击 `启动.vbs`；轻量 GUI 首次准备资源需联网。
2. 点击“一键替换”。存在有效原生基线时执行字体构建与实际绘制检查；当前字体已被修改或无法确认原始状态时，阅读并确认警告后直接安装 Apple 原版字体。
3. 在 UAC 提示中允许管理员操作；界面显示“待重启”后，保存工作并重启电脑。
4. 重启后重新打开工具验证显示，并用随包的 `应用显示验收.html` 在 Edge、记事本和 Win＋句号输入后的正文中核对效果。

工具不会自动重启。重启前可点击“取消待重启操作”；已经替换且原始备份校验有效时可点击“恢复原生”，然后再次重启。恢复流程使用本机备份，可离线执行。没有有效备份时按钮禁用，并明确提示无法由本程序恢复 Windows 原始字体。

离线版 GUI / CLI 直接使用包内字体，不额外生成约 245 MiB 的字体缓存；轻量 GUI / CLI 联网下载的字体共用缓存。缓存位于 `%LOCALAPPDATA%\AppleEmojiSwitcher\cache`，原始备份和事务资料位于 `%ProgramData%\AppleEmojiSwitcher`。工具不修改全局 Python、PATH 或系统代理。

CLI 能恢复 GUI 已安装的字体，重复安装不会替换现有模式。存在有效备份时，切换完整／极简模式须先恢复原生并重启；没有有效备份时无法由本程序完成恢复步骤。

当前字体被其他工具修改、原始状态无法确认或原始备份损坏时，“一键替换”仍可用。确认警告后跳过原始备份，状态记录为 `BackupSkipped` / `NoTrustedOriginalBackup`；不会覆盖已有备份，也不会把修改过的字体冒充原始备份。可确认原生时仍先尝试备份；若创建失败，仅在用户已确认允许跳过且事务能安全继续时替换。

没有可信原生输入时，GUI 与 CLI 一样直接使用校验过的 Apple 原版字体，不进行原生补齐。待重启操作仍可取消。字体资源校验、管理员权限、事务目录保护、权限回退和日志继续保留。

离线安装器只安装应用及资源，系统字体替换由用户在 GUI 中发起。更新或卸载前请退出应用与占用安装文件的进程。卸载仅移除自身文件，保留未知用户文件、原生备份、缓存和面板状态；**卸载应用不会恢复系统字体**。需要恢复时，先在应用中使用“恢复原生”并按提示重启；没有可信原生备份时，仍无法由本程序恢复 Windows 原始字体。

## 兼容性说明

GUI 使用 Apple 优先规则，补齐本机原生支持的缺项，检查 Unicode Emoji 17.0 的肤色、国旗、键帽、性别和 ZWJ 组合。CLI 直接使用上游原版字体，不进行这些加工。

本机对英格兰、苏格兰、威尔士三面地区旗存在 Windows 布局差异，可能显示为黑旗。该局部差异只产生警告，默认不阻止替换。待安装字体损坏、资源校验失败或事务无法安全回退时仍会停止。单纯缺少可信原始备份不再阻止经确认的替换。

应用自己附带的表情图片不受系统字体替换影响；不同应用的字体引擎也可能造成显示差异。详细数字、证据和限制见 [VALIDATION.md](VALIDATION.md)，固定来源见 [SOURCES.md](SOURCES.md)，第三方组件说明见 [THIRD_PARTY.md](THIRD_PARTY.md)。

## 目录

- `AppleEmojiSwitcher.ps1`、`启动.vbs`：GUI 入口；`aes.cmd`：CLI 入口
- `builder`、`lib`、`native`：字体构建、系统事务和 Windows 渲染代码
- `tests`：自动化测试
- `docs`：公开验证摘要
- `scripts/package.py`：运行 `python scripts/package.py --variant all` 生成 GUI、CLI、Panel 三版 ZIP 及 SHA-256
- `scripts/generate-readme-comparison.py`：从指定字体生成 README 对比图，不修改系统字体

本工具只面向 Windows 10/11 x64。请保留发布包的目录结构，并在修改系统字体前保存未完成的工作。
