# 固定来源

完整应用的字体、运行时和构建数据以 `fonts.lock.json` 固定版本、下载地址、文件大小和 SHA-256。轻量包按需取得这些资源，离线 ZIP 与安装 EXE 包含同一份经锁文件校验的资源。

## 字体

- [samuelngs/apple-emoji-ttf Windows 构建](https://github.com/samuelngs/apple-emoji-ttf/releases/tag/macos-26-20260722-484daf4e)
- 固定文件：`AppleColorEmoji-Windows.ttf`
- 版本标签：`macos-26-20260722-484daf4e`
- SHA-256：`18e48f1785564fbf511241e0963b265057bfe742036d8543406c6ce07e48ec0b`

完整字体以该文件为底稿，从本机可信的 Segoe UI Emoji 补齐可用字形。CLI 与桌面版的原版模式直接使用锁定的 Apple TTF。字体与图案的权利归属见 [第三方组件与权利](THIRD_PARTY.md)。

## 运行时与数据

- [Python 3.13.15 Windows x64 嵌入式包](https://www.python.org/downloads/release/python-31315/)
- [Unicode Emoji 17.0 数据目录](https://www.unicode.org/Public/17.0.0/emoji/)
- [Unicode Emoji 17.0 variation sequences](https://www.unicode.org/Public/17.0.0/ucd/emoji/emoji-variation-sequences.txt)
- [FontTools 文档](https://fonttools.readthedocs.io/)
- [uharfbuzz 项目](https://github.com/harfbuzz/uharfbuzz)
- [Pillow 文档](https://pillow.readthedocs.io/)

## Windows 技术文档

- [Microsoft DirectWrite 彩色字体](https://learn.microsoft.com/en-us/windows/win32/directwrite/color-fonts)
- [Microsoft MoveFileExW](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-movefileexw)
- [OpenType cmap](https://learn.microsoft.com/en-us/typography/opentype/spec/cmap)
- [OpenType CBDT/CBLC](https://learn.microsoft.com/en-us/typography/opentype/spec/cbdt)

## Emoji 18.0 面板与覆盖数据

- [Unicode Emoji 18.0 完整序列](https://www.unicode.org/Public/18.0.0/emoji/emoji-test.txt)：3,963 个 fully-qualified 序列。
- [CLDR 49.0.0-ALPHA2](https://github.com/unicode-org/cldr-json/releases/tag/49.0.0-ALPHA2)：固定预发布快照，仅用于中文、英文名称和检索词。
- [Google Noto Emoji 固定提交](https://github.com/googlefonts/noto-emoji/tree/06121655d0e82f9cae6e7ba6feed4fa6fdbfc2a4)：Windows Compatible 字体为 Apple 字体缺少的候选提供预览图。

面板目录的版本、来源与哈希见 `picker/data/sources.json`，图像来源和校验值见 `picker/data/preview-report.json`。`builder/emoji18-new.txt` 从同一 Unicode 快照提取 19 个 Emoji 18.0 新增完整序列，供覆盖报告记录成形和实绘结果。主程序内置实绘示例与 README 的八组字体对比采用同一组字符，来源见 [对比图元数据](docs/images/windows-vs-apple.json)。
