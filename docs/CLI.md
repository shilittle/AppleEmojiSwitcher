# Apple Emoji Switcher CLI

Windows 10/11 x64 的极简便携版，与 [GUI 版](https://github.com/shilittle/AppleEmojiSwitcher) 共用字体下载校验、系统事务和原始备份。

解压后双击 `aes.cmd`，按中文数字菜单操作；也可以在终端运行：

```bat
aes.cmd install
aes.cmd install --allow-no-original-backup
aes.cmd restore
aes.cmd cancel
aes.cmd status
aes.cmd verify
aes.cmd help
```

`install` 安装固定版本的原版苹果字体；`restore` 安排恢复原生；`cancel` 取消本工具的待重启操作。`status` 查看状态，`verify` 核对文件、备份和权限，**不检查实际表情绘制**。

程序只把 `BackupValid=true` 的备份视为可恢复的 Windows 原始字体。`BackupExists` 或“资料存在”不代表备份可信；CLI 会在 `status` 和 `verify` 中明确区分“存在且已验证”“存在但未通过验证”和“不存在”。`restore` 没有有效备份时直接提示无法由本程序恢复，不会把当前字体伪造成原始备份。

如果当前 `seguiemj.ttf` 已被修改、状态异常、无法确认原生身份，或原始备份不可用，`status` 会显示相应警告（如 `NoTrustedOriginalBackup`、`BackupSkipped`、`BackupCorrupt`、`MissingOriginalBackup`）。这些状态允许用户在明确确认后继续 `install`；存在有效备份的 `ExternalDrift` 也可以继续安装，并保留该备份。继续时仍由系统事务负责管理员权限、启动替换、回滚和日志。

没有有效原始备份时，交互式 `install` 会先显示：

> 当前系统 Emoji 字体已被修改或无法确认原始状态，将跳过原始字体备份。继续后可能无法通过本程序恢复到 Windows 原始字体。

输入 `Y`、`是` 或 `确认` 才会继续；输入重定向或没有交互式终端不会被当作确认，因而不会下载资源或修改系统。对于已审阅风险的非交互调用，可显式使用 `aes.cmd install --allow-no-original-backup`；该选项只表示同意无可信备份时继续，工具仍会先尝试创建可信备份，且不会伪造、覆盖或把当前修改后的字体写成原始备份。未知选项会被拒绝。

CLI 不包含 Python、WPF、字体构建器或渲染组件，不补齐缺项、字号或文字形态。需要这些功能时使用 GUI 版。

首次字体下载约 **245 MiB**，固定为 `macos-26-20260722-484daf4e` Windows 构建，并按 SHA-256 和大小校验。优先复用 `%LOCALAPPDATA%\AppleEmojiSwitcher\cache`，原始备份位于 `%ProgramData%\AppleEmojiSwitcher`。工具不修改全局 Python、PATH 或代理。

只有修改系统时才请求管理员权限。显示“待重启”后，保存工作并重启；工具不会自动重启。再次运行 `verify` 检查结果。`restore`、`cancel`、`status`、`verify` 均不下载资源，恢复可离线执行。

两版共用原始备份，CLI 可恢复 GUI 安装的字体。已有本工具字体时 `install` 不重复安装；存在有效备份时，切换完整／极简模式须先 `restore` 并重启，再安装另一模式；没有有效备份时本程序无法完成该恢复步骤。不要删除 ProgramData 中的备份。

退出码：`0` 成功或无需操作；`3010` 已安排、需要重启；`1223` 管理员授权或无备份确认取消；`1` 其他失败。无参数运行进入菜单，有参数运行结束后直接返回。

`ExternalDrift` 表示当前文件身份与原生或安装记录不一致；如果它同时有有效原始备份，仍可继续安装，且恢复仍以该备份为准。运行 `aes.cmd status` 和 `aes.cmd verify` 可查看诊断输出，帮助排查注册路径、安装记录缺失，以及 Windows 更新或其他工具造成的字体变化。没有有效备份时，CLI 会明确说明无法由本程序恢复 Windows 原始字体。

部分应用使用自己的表情图片，不受系统字体替换影响。Apple 与 Microsoft 字体及图案归相应权利人所有，发布包不附带字体。固定资源见 `fonts.lock.json`；源码、第三方说明及验证范围见 [项目仓库](https://github.com/shilittle/AppleEmojiSwitcher)。
