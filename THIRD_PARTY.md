# 第三方组件与权利

## 字体与预览

Apple Emoji、Microsoft Segoe UI Emoji 的字体、图案与数据归各自权利人。轻量 GUI 和 CLI 包按需取得 `fonts.lock.json` 指定的 Apple TTF，离线安装包和 ZIP 内置与其逐字节一致的文件。Windows 原生补齐素材和恢复备份均取自本机。

主程序内置 Windows 与 Apple 字体的八组实绘示例，图案随相应字体的权利归属。对比图来源与校验值见 `docs/images/windows-vs-apple.json`。增强面板与应用图标使用固定来源的预览图，面板以 Apple 图案为主，缺项使用 Noto。

- **Unicode Emoji 18.0、CLDR 49.0.0-ALPHA2** 提供面板目录及中英文搜索数据，采用 Unicode License V3。许可见 `picker/data/LICENSE.txt`，固定来源与校验值见 `picker/data/sources.json`。
- **Google Noto Emoji** 的 Windows Compatible 字体固定在提交 `06121655d0e82f9cae6e7ba6feed4fa6fdbfc2a4`，采用 SIL Open Font License 1.1。许可见 `picker/data/NOTO-LICENSE.txt`，取图来源和校验值见 `picker/data/preview-report.json`。
- 面板 EXE 的 `AesPicker.Assets` 资源包含 72 × 72 调色板压缩预览、候选目录及许可。包含面板的运行 ZIP 还在 `licenses/` 附许可原文。

## 运行与构建依赖

桌面应用和浮窗使用 Windows 自带的 .NET Framework、WPF 与 Win32 API，面板的托盘图标和菜单使用 WinForms。字体事务及脚本入口使用 64 位 Windows PowerShell 5.1。

- **CPython 3.13.15** — Python Software Foundation License，随嵌入式运行时分发。
- **FontTools 4.64.0** — MIT，许可随 wheel 提供。
- **uharfbuzz 0.56.1** — MIT，HarfBuzz 部分适用其上游许可。
- **Pillow 12.3.0** — HPND，许可及内置依赖的声明随 wheel 提供。
- **Unicode 17.0** 的序列与变体数据用于字体构建，适用 Unicode License V3。
- **EmojiRender** 是项目内的 C++ 工具，调用 Windows 的 DirectWrite、Direct2D、D3D11 和 WIC，静态链接 C++ 运行库。
- **NSIS 3.11** 用于生成本地离线安装 EXE，采用 Unicode 和 LZMA。构建器是开发工具。

离线包保留锁定依赖的原始归档及归档内的许可。项目中的 `fonts.lock.json` 与 `SOURCES.md` 记录源文件、固定版本和哈希。

源码中的历史面板数据采用 Unicode Emoji 17.0 / CLDR 48.0.0，许可见 `native/panel/data/LICENSE.md`。历史调查使用的 MinHook 1.3.4 固定在提交 `c3fcafdc10146beb5919319d0683e44e3c30d537`，许可及反汇编组件声明见 `native/panel/vendor/minhook/LICENSE.txt`。这些历史材料随完整源码保留。
