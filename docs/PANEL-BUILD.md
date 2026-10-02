# 面板构建与发布

面板使用 Windows 自带的 .NET Framework 4.5+、WinForms 和 Win32 API。用户只需一个 EXE；Python 和 Pillow 仅在开发机器构建时使用。

## 构建

在 Windows 源码目录运行：

```powershell
python -m pip install Pillow
python scripts/build-picker.py
python scripts/package.py --variant exe
```

`native/picker/build-picker.cmd` 调用同一个 Python 构建入口。`VERSION` 是程序集版本与发布文件名的共同来源。面板构建无需安装 .NET SDK、恢复 NuGet 包或下载字体。生成全部发布包时，先在安装了 MSVC 的机器上运行 `native/build-EmojiRender.cmd` 构建完整字体管理器的原生渲染工具，再运行 `python scripts/package.py --variant all`。

构建首先核验原始预览清单，将目录、预览与许可打成嵌入资源，然后调用 Windows Framework C# 编译器生成 `bin/PanelController.exe`。资源直接从程序集读取，不在运行时释放数千个文件。构建缓存同时核对输入与输出内容；资源或代码变化会重新构建，输出损坏也不能命中缓存。

## 组件边界

- `Catalog.cs`：目录模型、序列保真、搜索与分类。
- `PanelUi.cs`：窗口、网格、键盘选择与界面状态。
- `PickerAssets.cs`：嵌入资源与开发时散文件读取。
- `NativeInput.cs`：快捷键、目标窗口、Unicode 输入。
- `Lifecycle.cs`：单实例、当前用户安装、登录启动、停用和卸载。
- `Program.cs`：EXE 入口与 JSON 控制协议。

## 发布产物

| 文件 | 内容 |
| --- | --- |
| `AppleEmojiPanel-版本.exe` | 双击即用的独立离线面板 |
| `AppleEmojiSwitcher-Panel-版本.zip` | 面板、传统脚本入口和使用说明 |
| `AppleEmojiSwitcher-版本.zip` | 字体管理 GUI、CLI 与面板的运行包 |
| `AppleEmojiSwitcher-CLI-版本.zip` | 原有极简字体管理 CLI |
| `AppleEmojiSwitcher-Source-版本.zip` | 完整源码、原始预览、固定数据和构建测试工具 |
| `AppleEmojiSwitcher-Offline-版本.zip` | GUI、CLI、面板及全部固定字体和运行资源 |
| `AppleEmojiSwitcher-Offline-Setup-版本.exe` | 同一离线载荷的中文安装向导，使用 LZMA 压缩 |

源码包保留原始预览，便于核验与重新压缩；运行包只携带嵌入 EXE，不重复携带开发资料或原图。每项产物都有 SHA-256；ZIP 内另有逐文件清单。

离线包需要额外提供已校验的字体资源缓存，不包含在默认 `--variant all` 中。离线 ZIP 使用 `python scripts/package.py --variant offline --resource-cache 路径` 生成；安装 EXE 的 NSIS 构建方法见 [离线安装说明](OFFLINE-INSTALLER.md)。

## 验证

```powershell
python tests/Test-PickerAssets.py
python tests/Test-PickerCatalog.py
python tests/Test-Packages.py
powershell -NoProfile -Sta -ExecutionPolicy Bypass -File tests/Test-PickerUi.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Test-PickerLifecycle.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Test-PickerProtocol.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Test-PanelFrontend.ps1
```

目录测试不修改系统字体。生命周期测试使用隔离的用户目录、注册表和进程信号；跨应用输入、实体快捷键、跨显示器 DPI 与真实登录流程的验证范围见 `PANEL-VALIDATION.md`。
