# 内嵌字体的离线安装包

`AppleEmojiSwitcher-Offline-Setup-版本.exe` 是当前用户的 Windows 10/11 x64 安装器。它内嵌 `fonts.lock.json` 锁定的 Apple Emoji TTF、嵌入式 Python、三个 wheel 和四个 Unicode 数据文件，因此安装与首次资源准备不下载字体或这些固定资源。

安装目录默认为 `%LOCALAPPDATA%\Programs\AppleEmojiSwitcher`。完成页可启动 GUI；真正的字体替换仍必须由用户在 GUI 中点击“一键替换”发起。安装器不修改系统字体、登录启动、重启设置、`ProgramData` 备份，也不修改已有面板状态或用户缓存。

开始菜单会创建字体切换器和表情面板两个快捷方式。桌面快捷方式默认不选。卸载先验证安装目录的专属标记与（存在时的）当前用户卸载记录，再逐项删除自己的已安装文件；它不会递归删除安装目录，未知用户文件、`ProgramData` 备份、`LocalAppData` 缓存和面板状态均会保留。

卸载应用不会自动恢复系统字体。需要恢复时，请先在应用中使用“恢复原生”并按提示重启；恢复需要有效的原生备份。

## 构建

使用 Windows、Python/Pillow 和 Unicode NSIS 3.11。完整源码首次构建时先运行 `native/build-EmojiRender.cmd`（需要 MSVC）生成渲染工具；安装器脚本会自动构建面板。资源缓存必须已经通过锁文件校验，构建器不下载资源：

```powershell
python scripts/build-installer.py `
  --resource-cache "$env:LOCALAPPDATA\AppleEmojiSwitcher\cache" `
  --makensis "C:\path\to\makensis.exe"
```

生成 `dist\AppleEmojiSwitcher-Offline-Setup-版本.exe` 与相邻 SHA-256 文件。构建期间所有载荷和 NSIS include 文件都在系统临时目录中创建并自动删除。NSIS 使用 Unicode、用户范围安装和固实 LZMA 压缩。

## 隔离冒烟安装

可用测试脚本在系统临时目录验证真实安装包，不写快捷方式或卸载注册表，也不替换系统字体：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Test-OfflineInstaller.ps1 `
  -Installer dist/AppleEmojiSwitcher-Offline-Setup-1.4.1.exe
```

`/NOSHORTCUTS` 和 `/NOREGISTRY` 只用于隔离测试：前者不创建任何快捷方式，后者不写卸载注册表。它们不改变普通交互安装的检查、资源校验或卸载文件所有权规则。

测试覆盖含空格及 Unicode 的安装路径、资源清单、已占用文件的更新/卸载拒绝、正常升级、隔离模式切换拒绝、空缓存下零下载的资源准备，以及卸载保留用户文件。手动调用 NSIS 时，`/D=完整路径` 须作为最后一段参数且不在路径外加引号。
