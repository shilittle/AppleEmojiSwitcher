# Apple Emoji Switcher CLI

在 Windows 10/11 x64 上安装固定的 Apple 原版 Emoji 字体，或管理桌面版与 CLI 共用的原生备份和待重启事务。需要 64 位 Windows PowerShell 5.1，ZIP 解压后双击 `aes.cmd` 可打开中文菜单。

## 命令

| 命令 | 行为 |
| --- | --- |
| `aes.cmd install` | 准备固定 Apple 原版字体，安排重启替换 |
| `aes.cmd restore` | 使用已验证的 Windows 原生备份安排恢复 |
| `aes.cmd cancel` | 取消本工具的待重启操作 |
| `aes.cmd status` | 查看字体模式、系统状态和备份情况 |
| `aes.cmd verify` | 核验字体文件、备份和权限。可在桌面版检查完整字体的实际绘制 |
| `aes.cmd help` | 显示命令帮助 |
| `aes.cmd menu` | 打开中文数字菜单，等同于无参数运行 |

首次资源准备使用约 245 MiB 的 `macos-26-20260722-484daf4e` 字体，按 `fonts.lock.json` 校验大小和 SHA-256。轻量包从 `%LOCALAPPDATA%\AppleEmojiSwitcher\cache` 读取或下载，离线包直接读取包内 TTF。`restore`、`cancel`、`status` 和 `verify` 均可离线执行。

变更系统字体时会请求管理员授权。看到待重启状态后，保存工作并手动重启，再运行 `aes.cmd verify`。桌面版的完整模式还提供本机字形补齐、文字形态保留和实际绘制核验。

## 备份与模式切换

原始字体备份位于 `%ProgramData%\AppleEmojiSwitcher`。`status` 和 `verify` 分别报告备份存在与校验结果，只有 `BackupValid=true` 的备份可供恢复。`ExternalDrift` 表示当前字体与原生或既有安装记录不符，程序会保留已有的有效备份。只有确认当前文件由本工具安装后，才能安排恢复。

缺少有效备份且当前状态需要确认时，交互式 `install` 接受 `Y`、`是` 或 `确认`。非交互调用需显式使用 `aes.cmd install --allow-no-original-backup`，重定向的输入不作为确认。该选项仅用于 `install`，程序仍会尽可能备份可信原生字体，保留已有备份。

CLI 可以恢复桌面版安装的字体。重复执行 `install` 会沿用当前已安装的模式。切换完整与原版模式时，先恢复原生并重启，再选另一种安装方式。

## 退出码

| 退出码 | 含义 |
| --- | --- |
| `0` | 成功或无需操作 |
| `3010` | 存在需要重启的字体操作 |
| `1223` | 拒绝管理员授权或取消无有效备份的安装确认 |
| `1` | 其他失败，详见命令输出 |
