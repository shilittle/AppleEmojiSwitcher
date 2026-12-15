# Apple Emoji Switcher

在 Windows 10/11 x64 上切换 Apple Emoji 系统字体，或单独用增强面板搜索、预览和输入表情。2.0.0 为本地版本。桌面版和命令脚本使用 64 位 Windows PowerShell 5.1，单文件面板使用 Windows 自带的 .NET Framework。

![Apple Emoji Switcher 2.0.0 主窗口](docs/images/main-2.0.0.png)

## 切换系统字体

1. 在安装目录或解压后的完整目录中运行 `AppleEmojiSwitcher.exe`，也可以沿用 `启动.vbs`。主窗口内置八组实绘示例。本机有原生字体及锁定的 Apple 字体时，可输入最多八个表情自行对比。
2. 在「字体」页点击「切换到 Apple」。有可信的 Windows 原生字体时，程序补齐 Apple 字体的缺项，检查候选字体的实际绘制，并在替换前保存原始备份。无法确认原生字体时，可在确认后安装固定的 Apple 原版字体。
3. 授予系统变更所需的管理员权限。状态显示待重启后，保存工作，再手动重启或点击「立即重启」并确认。重启前可以「取消待重启操作」。
4. 重启后打开主程序，点击「检查显示」。完整模式会核验系统实际绘制，Apple 原版模式核验字体文件和权限。备份有效时可点击「恢复 Windows」，再次重启后生效。

轻量包按需下载并校验资源，Apple 字体约 245 MiB。离线包直接读取包内同一份 TTF 和构建依赖。用户缓存位于 `%LOCALAPPDATA%\AppleEmojiSwitcher\cache`，原始字体备份位于 `%ProgramData%\AppleEmojiSwitcher`。 [离线安装说明](docs/OFFLINE-INSTALLER.md)

## 增强表情面板

![Apple Emoji Switcher 2.0.0 增强表情面板](docs/images/panel-2.0.0.png)

从主窗口「增强面板」页打开，或直接运行单文件 `AppleEmojiPanel-2.0.0.exe`。在输入框里按 **Win + .** 或 **Win + ;**，输入中英文关键词或码位，再点击表情或按 **Enter**。两个快捷键可独立开关，主题提供跟随系统、浅色和深色。

右键有变体的表情可展开变体，右键其他表情可切换收藏。**F2** 收藏或取消收藏，**F3** 展开或收起变体。**Ctrl + C** 优先复制搜索框选中的文字，否则复制当前表情。 [面板使用说明](docs/PANEL.md)

面板内置 **3,963 个 Emoji 18.0 完整序列**，以 Apple 预览为主，缺项使用 Noto 图片。19 个 Emoji 18.0 新增序列均可用 Noto 预览和选取，本机当前字体实测这 19 个序列均缺字。面板插入 Unicode 字符，正文由目标应用绘制。

## Windows 与 Apple 实绘对比

![Windows 与 Apple 的八组 Emoji 实绘对比](docs/images/windows-vs-apple.png)

两行分别使用 Windows 11 23H2 的 Segoe UI Emoji 和固定版本的 Apple Emoji，以相同字符和字号绘制。英格兰、苏格兰和威尔士旗在本机的 Windows 布局中可能显示为黑旗，作为兼容性警告记录。各应用实际外观取决于所用字体和渲染引擎。 [对比图来源](docs/images/windows-vs-apple.json) · [历史验证](VALIDATION.md)

## 构建与其他入口

- `scripts/build-desktop.py` 构建根目录的 C# WPF 主程序 `AppleEmojiSwitcher.exe`。`scripts/build-picker.py` 构建 WPF 面板 `bin/PanelController.exe`，构建步骤见 `docs/PANEL-BUILD.md`。
- `python scripts/package.py --variant all` 生成轻量 GUI、CLI、面板、源码 ZIP 和单文件面板。离线 ZIP 与 NSIS 安装包另行构建。 [离线安装与构建](docs/OFFLINE-INSTALLER.md)
- `aes.cmd` 管理固定的 Apple 原版字体，`panel.cmd` 管理增强面板。 [字体 CLI](docs/CLI.md) · [面板命令](docs/PANEL.md#命令)

[更新记录](CHANGELOG.md) · [固定资源来源](SOURCES.md) · [第三方组件与权利](THIRD_PARTY.md)
