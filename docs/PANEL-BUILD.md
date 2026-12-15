# 构建桌面应用与增强面板

在 Windows 10/11 x64 源码根目录构建。主程序和浮窗都使用 C# 5 与 Windows 自带的 .NET Framework 4.x WPF，编译使用 Framework 的 `csc.exe`。准备 Python 及 Pillow 即可编译这两个 EXE。运行桌面后端或 PowerShell 脚本时使用 64 位 Windows PowerShell 5.1，中文 PowerShell 源文件保存为 UTF-8 BOM。

## 编译

```powershell
python -m pip install Pillow
python scripts/build-desktop.py
python scripts/build-picker.py
```

- `scripts/build-desktop.py` 在根目录生成 `AppleEmojiSwitcher.exe`。窗口与后台调用位于 `native/desktop/`，字体状态、资源准备及系统事务由 `AppleEmojiSwitcher.ps1` 和 `lib/` 执行。
- `scripts/build-picker.py` 生成 `bin/PanelController.exe`，也可通过 `native/picker/build-picker.cmd` 调用。`native/picker/` 处理目录、搜索、收藏、浮窗定位、输入和面板生命周期。
- 两个程序嵌入 `native/views/` 的 WPF 界面，共用主题和偏好读取代码。面板会校验 `picker/data/` 的目录和原始预览，将压缩预览、目录和许可嵌入 `AesPicker.Assets`，运行时直接读取。两个 EXE 均从 `VERSION` 取得版本。

完整包使用 `bin/EmojiRender.exe` 做字体绘制。需要重新编译时，安装含 x64 工具和 Windows SDK 的 MSVC Build Tools，确保 `bin\` 目录存在，再运行 `native\build-EmojiRender.cmd`。绘制工具的参数见 [渲染器说明](../native/README.md)。

## 本地打包

```powershell
python scripts/package.py --variant exe
python scripts/package.py --variant all
```

按用途运行其中一条即可，默认写入 `dist\`。打包脚本按产物需要调用桌面与面板构建，GUI 及离线包还需要已有的 `bin/EmojiRender.exe` 和 README 实图。

| `--variant` | 产物 |
| --- | --- |
| `exe` | `AppleEmojiPanel-2.0.0.exe`，独立离线面板 |
| `gui` | `AppleEmojiSwitcher-2.0.0.zip`，主程序、CLI、字体构建与增强面板 |
| `cli` | `AppleEmojiSwitcher-CLI-2.0.0.zip`，极简字体 CLI |
| `panel` | `AppleEmojiSwitcher-Panel-2.0.0.zip`，面板与脚本入口 |
| `source` | `AppleEmojiSwitcher-Source-2.0.0.zip`，源码、原始预览和构建测试工具 |
| `offline` | `AppleEmojiSwitcher-Offline-2.0.0.zip`，GUI 包与全部锁定资源 |
| `all` | `gui`、`cli`、`panel`、`source`、`exe` |

每个产物附 SHA-256，ZIP 内含文件校验清单。离线 ZIP 使用 `--variant offline --resource-cache 路径`，中文安装 EXE 使用 `scripts/build-installer.py`。 [离线构建说明](OFFLINE-INSTALLER.md)

## 检查入口

```powershell
python tests/Test-PickerAssets.py
python tests/Test-PickerCatalog.py
python tests/Test-Packages.py
powershell -NoProfile -Sta -ExecutionPolicy Bypass -File tests/Test-UiLayout.ps1
powershell -NoProfile -Sta -ExecutionPolicy Bypass -File tests/Test-PickerUi.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Test-PickerLifecycle.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Test-PickerProtocol.ps1
```

WPF 测试运行实际窗口逻辑，生命周期脚本使用隔离的用户目录与注册表路径。验收与历史结果见 [面板验收](PANEL-ACCEPTANCE.md) 和 [历史验证记录](PANEL-VALIDATION.md)。
