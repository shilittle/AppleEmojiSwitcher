# 离线安装与便携运行

离线安装包 `AppleEmojiSwitcher-Offline-Setup-2.0.0.exe` 和便携 ZIP `AppleEmojiSwitcher-Offline-2.0.0.zip` 共用同一载荷。两者都随附锁定的 Apple Emoji TTF、Windows x64 嵌入式 Python、三个 wheel 和四个 Unicode 17.0 数据文件。运行环境为 Windows 10/11 x64 和 64 位 Windows PowerShell 5.1。

## 安装、切换与卸载

- **安装包**默认安装到 `%LOCALAPPDATA%\Programs\AppleEmojiSwitcher`，在开始菜单添加主程序和表情面板入口。安装完成可启动 `AppleEmojiSwitcher.exe`，桌面快捷方式可选。
- **便携包**解压后运行根目录的 `AppleEmojiSwitcher.exe`，也可运行 `启动.vbs`。运行时按 `fonts.lock.json` 直接校验并读取 `resources/` 下的包内资源。资源缺失或校验失败时会报错，修复时请重新使用完整离线包。
- **切换字体**在主程序中点击「切换到 Apple」后安排，需管理员授权并在重启后生效。安装向导只部署应用。恢复依赖本机有效原生备份，如需恢复，先在主程序点「恢复 Windows」并重启。
- **卸载**按安装标记和当前用户的卸载记录核对归属，移除安装包拥有的文件和快捷方式。未登记的用户文件、用户缓存、独立面板状态与 `%ProgramData%\AppleEmojiSwitcher` 中的备份会保留。通过面板自身启用的登录启动由独立面板管理，可用 `panel.cmd uninstall` 移除。

Apple Emoji TTF 与锁文件指定的上游文件逐字节一致，字体与图案的权利归各自权利人。原生补齐素材和恢复备份取自本机。 [第三方组件与权利](../THIRD_PARTY.md)

## 本地构建

在完整源码根目录准备 Python、Pillow、`bin/EmojiRender.exe` 及 README 实图。需要重编渲染器时，用 MSVC Build Tools 运行 `native\build-EmojiRender.cmd`。安装 EXE 另需 Unicode NSIS 3.11。

从已准备的缓存取得锁文件列出的全部文件，保留 `font`、`runtime`、`wheels`、`unicode` 四个子目录。打包脚本逐项校验文件大小和 SHA-256，资源由传入的缓存提供。

```powershell
$resourceCache = "$env:LOCALAPPDATA\AppleEmojiSwitcher\cache"
python scripts/package.py --variant offline --resource-cache "$resourceCache"
python scripts/build-installer.py --resource-cache "$resourceCache" --makensis "C:\path\to\makensis.exe"
```

两条命令均会构建桌面与面板。产物和对应的 SHA-256 文件默认位于 `dist\`。NSIS 使用当前用户安装与固实 LZMA 压缩，构建载荷和 include 文件暂存于系统临时目录。`makensis.exe` 在 PATH 中时可省略 `--makensis`，只需校验和暂存载荷时可使用 `--dry-run`。

## 隔离冒烟测试

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Test-OfflineInstaller.ps1 `
  -Installer dist/AppleEmojiSwitcher-Offline-Setup-2.0.0.exe
```

测试使用系统临时目录和 `/NOSHORTCUTS /NOREGISTRY`，跳过快捷方式和卸载注册登记。测试覆盖 Unicode 路径、载荷清单、占用文件处理、覆盖安装、离线资源准备和卸载文件归属。手工传入 NSIS 的 `/D=完整路径` 时，将它放在最后且不加引号。
