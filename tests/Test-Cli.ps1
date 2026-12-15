[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$packageRoot = Split-Path -Parent $PSScriptRoot
$cliPath = Join-Path $packageRoot 'AppleEmojiSwitcher.Cli.ps1'
$fixtureName = 'AesCliFixture-' + [guid]::NewGuid().ToString('N')
$fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) $fixtureName
$originalLocalAppData = $env:LOCALAPPDATA

function Assert-AesCliTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function New-AesCliTestJunction {
    param([Parameter(Mandatory = $true)][string]$Link, [Parameter(Mandatory = $true)][string]$Target)
    [IO.Directory]::CreateDirectory($Target) | Out-Null
    $command = 'mklink /J "' + $Link + '" "' + $Target + '"'
    & $env:ComSpec /d /c $command | Out-Null
    if ($LASTEXITCODE -ne 0) { throw ('无法创建隔离测试 junction：{0}' -f $Link) }
}

try {
    # Dot-sourcing only defines functions because the entry script checks its
    # invocation name.  The tests replace boundary functions below; no font,
    # UAC, registry, queue, or network operation is reached.
    . $cliPath
    Initialize-AesCliRuntime

    Assert-AesCliTest ((Resolve-AesCliCommand 'INSTALL') -eq 'Install') 'install 命令未被识别。'
    Assert-AesCliTest ((Resolve-AesCliCommand ' verify ') -eq 'Verify') 'verify 命令未被识别。'
    Assert-AesCliTest ((Resolve-AesCliCommand 'unknown') -eq $null) '未知命令被误接受。'
    Assert-AesCliTest ((Resolve-AesCliMenuChoice '1') -eq 'Install') '菜单 1 未映射到 install。'
    Assert-AesCliTest ((Resolve-AesCliMenuChoice '0') -eq 'Exit') '菜单 0 未映射到退出。'
    $eofChoice = @(Resolve-AesCliMenuChoice $null)
    Assert-AesCliTest ($eofChoice.Count -eq 1 -and $null -eq $eofChoice[0]) 'EOF 未被当作退出处理。'

    Assert-AesCliTest ((Get-AesCliStateExitCode @{ Status = 'PendingInstall'; RestartRequired = $true }) -eq 3010) '待重启状态没有返回 3010。'
    Assert-AesCliTest ((Get-AesCliStateExitCode @{ Status = 'Denied' }) -eq 1) '事务拒绝没有返回失败码。'
    Assert-AesCliTest ((Get-AesCliStateExitCode @{ Status = 'Cancelling'; RestartRequired = $true }) -eq 1) '取消未完成时错误提示为应重启。'

    $driftState = [ordered]@{
        Status = 'ExternalDrift'
        CurrentFont = 'C:\Windows\Fonts\seguiemj.ttf'
        CurrentHash = ('a' * 64)
        OriginalHash = ('b' * 64)
        RecordedOutputHash = ('c' * 64)
        FontRegistryValue = 'seguiemj.ttf'
        FontOwner = 'TrustedInstaller'
        DiagnosticCode = 'FontBytesChanged'
        BackupPath = 'C:\ProgramData\AppleEmojiSwitcher\original\seguiemj.ttf'
        BackupExists = $true
        BackupValid = $true
        Reason = 'Current font bytes differ from both recorded identities.'
    }
    $driftDetails = Get-AesCliExternalDriftDetails -State $driftState
    foreach ($expected in @('实际字体路径：', '实际字体 SHA-256：', '原始备份 SHA-256：', '记录输出 SHA-256：', '字体注册值：', '字体所有者：', '诊断码：FontBytesChanged', '原因：', '请勿删除原始备份', 'Windows 更新', '其他工具修改')) {
        Assert-AesCliTest ($driftDetails -match [regex]::Escape($expected)) ('ExternalDrift 诊断缺少：' + $expected)
    }
    $emptyDriftDetails = Get-AesCliExternalDriftDetails -State @{ Status = 'ExternalDrift' }
    Assert-AesCliTest ($emptyDriftDetails -match '没有有效的原始字体备份') '缺少字段的 ExternalDrift 没有保留无备份安全提示。'
    Assert-AesCliTest ((Get-AesCliExternalDriftDetails -State @{ Status = 'Installed' }) -eq '') '正常 Installed 状态错误显示了外部改动诊断。'
    $driftVerifyMessage = Get-AesCliVerifyMessage -Verification @{ VerificationPassed = $false } -State $driftState
    Assert-AesCliTest ($driftVerifyMessage -match '外部字体改动' -and $driftVerifyMessage -match '只读核验') 'verify 没有以中文说明 ExternalDrift 的只读诊断边界。'

    [IO.Directory]::CreateDirectory($fixtureRoot) | Out-Null
    $env:LOCALAPPDATA = Join-Path $fixtureRoot 'local'

    $reparseTarget = Join-Path $fixtureRoot 'reparse-target'
    $rootJunction = Join-Path $fixtureRoot 'root-junction'
    New-AesCliTestJunction -Link $rootJunction -Target $reparseTarget
    $script:AesCliDataRoot = $rootJunction
    $rootJunctionRejected = $false
    try { Initialize-AesCliDirectories } catch { $rootJunctionRejected = $_.Exception.Message -match '重解析点' }
    Assert-AesCliTest $rootJunctionRejected 'CLI 数据根的 junction 没有被拒绝。'

    $logsParent = Join-Path $fixtureRoot 'logs-parent'
    [IO.Directory]::CreateDirectory($logsParent) | Out-Null
    New-AesCliTestJunction -Link (Join-Path $logsParent 'logs') -Target (Join-Path $fixtureRoot 'logs-target')
    $script:AesCliDataRoot = $logsParent
    $logsJunctionRejected = $false
    try { Initialize-AesCliDirectories } catch { $logsJunctionRejected = $_.Exception.Message -match '重解析点' }
    Assert-AesCliTest $logsJunctionRejected 'CLI logs 目录的 junction 没有被拒绝。'

    $script:AesCliDataRoot = $null

    $fontPath = Join-Path $fixtureRoot '固定 字体.ttf'
    [IO.File]::WriteAllBytes($fontPath, [byte[]](1, 2, 3, 4, 5, 6))
    $fontHash = (Get-FileHash -LiteralPath $fontPath -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-AesCliTest ((Assert-AesCliPinnedFont -FontPath $fontPath -PinnedSpec @{ sha256 = $fontHash; size = 6 }) -eq [IO.Path]::GetFullPath($fontPath)) '固定字体的哈希与大小校验失败。'
    $badPinned = $false
    try { Assert-AesCliPinnedFont -FontPath $fontPath -PinnedSpec @{ sha256 = ('0' * 64); size = 6 } | Out-Null } catch { $badPinned = $true }
    Assert-AesCliTest $badPinned '错误固定字体哈希被接受。'

    $script:fakeState = @{ Supported = $true; Status = 'Installed'; InstallationMode = 'Built'; BackupExists = $true; BackupValid = $true; WindowsVersion = '10.0'; Build = 22631; Architecture = 'x64' }
    $script:resourceCalls = 0
    $script:mutationCalls = 0
    function Get-AesCliSystemState { return $script:fakeState }
    function Show-AesCliState { param($State) }
    function Write-AesCliInfo { param($Message) }
    function Write-AesCliWarning { param($Message) }
    function Write-AesCliError { param($Message) }
    function Initialize-AesFontResource { param($PackageRoot, $CacheRoot, $Progress, $Cancelled) $script:resourceCalls++; return @{ AppleFont = $fontPath; CacheRoot = $fixtureRoot } }
    function Get-AesPinnedFontSpec { param($PackageRoot) return @{ sha256 = $fontHash; size = 6 } }
    function Assert-AesCliPinnedFont { param($FontPath, $PinnedSpec) return $FontPath }
    $script:lastMutationAllowNoOriginalBackup = $false
    function Invoke-AesCliMutation { param($Action, $FontPath, [switch]$AllowNoOriginalBackup) $script:mutationCalls++; $script:lastMutationAllowNoOriginalBackup = [bool]$AllowNoOriginalBackup; return @{ ExitCode = 3010; Message = '已安排'; State = @{ Status = 'PendingInstall'; InstallationMode = 'Pinned'; RestartRequired = $true } } }

    $modeConflictCode = Invoke-AesCliInstall
    Assert-AesCliTest ($modeConflictCode -eq 0) '已有 GUI 完整模式安装没有作为无重复操作返回 0。'
    Assert-AesCliTest ($script:resourceCalls -eq 0 -and $script:mutationCalls -eq 0) '已有 GUI 安装仍触发了下载或排队。'

    $script:fakeState = @{ Supported = $true; Status = 'OriginalWithBackup'; InstallationMode = 'Original'; BackupExists = $true; BackupValid = $true; WindowsVersion = '10.0'; Build = 22631; Architecture = 'x64' }
    $eligibleCode = Invoke-AesCliInstall
    Assert-AesCliTest ($eligibleCode -eq 3010) '原生状态的极简安装没有保留待重启返回码。'
    Assert-AesCliTest ($script:resourceCalls -eq 1 -and $script:mutationCalls -eq 1) '合格状态没有仅准备一次固定字体并安排事务。'

    foreach ($warningStatus in @('NoTrustedOriginalBackup', 'BackupSkipped', 'BackupCorrupt', 'MissingOriginalBackup')) {
        $decision = Get-AesCliInstallDecision -State @{ Supported = $true; Status = $warningStatus; BackupExists = $false; BackupValid = $false }
        Assert-AesCliTest ($decision.Kind -eq 'Eligible' -and [bool]$decision.NeedsConfirmation) ($warningStatus + ' 仍被错误阻止，或没有要求无备份确认。')
        Assert-AesCliTest ([string]$decision.Warning -match '无法通过本程序恢复到 Windows 原始字体') ($warningStatus + ' 缺少不可恢复警告。')
    }
    $driftEligible = Get-AesCliInstallDecision -State @{ Supported = $true; Status = 'ExternalDrift'; BackupExists = $true; BackupValid = $true }
    Assert-AesCliTest ($driftEligible.Kind -eq 'Eligible' -and -not [bool]$driftEligible.NeedsConfirmation) '有有效备份的 ExternalDrift 没有保持可安装。'
    $driftNoBackup = Get-AesCliInstallDecision -State @{ Supported = $true; Status = 'ExternalDrift'; BackupExists = $false; BackupValid = $false }
    Assert-AesCliTest ($driftNoBackup.Kind -eq 'Eligible' -and [bool]$driftNoBackup.NeedsConfirmation) '无有效备份的 ExternalDrift 没有进入确认路径。'

    $statusState = @{ Supported = $true; Status = 'NoTrustedOriginalBackup'; BackupExists = $true; BackupValid = $false; BackupStatus = 'BackupSkipped'; BackupReason = '未创建'; WindowsVersion = '10.0'; Build = 22631; Architecture = 'x64' }
    Assert-AesCliTest ((Get-AesCliBackupDisplay -State $statusState) -match '存在但未通过验证，不可用于恢复') 'status 没有诚实区分无效备份。'
    Assert-AesCliTest ((Get-AesCliExternalDriftDetails -State $statusState) -match '没有有效的原始字体备份') 'status 没有显示无可信备份警告。'

    $script:fakeState = @{ Supported = $true; Status = 'NoTrustedOriginalBackup'; InstallationMode = 'Unknown'; BackupExists = $false; BackupValid = $false; WindowsVersion = '10.0'; Build = 22631; Architecture = 'x64' }
    $script:resourceCalls = 0
    $script:mutationCalls = 0
    $script:consentCalls = 0
    function Read-AesCliNoBackupConsent { param($State, $Warning) $script:consentCalls++; return $false }
    $refusedCode = Invoke-AesCliInstall
    Assert-AesCliTest ($refusedCode -eq 1223) '拒绝无备份确认没有返回取消码。'
    Assert-AesCliTest ($script:consentCalls -eq 1 -and $script:resourceCalls -eq 0 -and $script:mutationCalls -eq 0) '拒绝无备份确认仍下载或修改了系统。'

    function Read-AesCliNoBackupConsent { param($State, $Warning) $script:consentCalls++; return $true }
    $confirmedCode = Invoke-AesCliInstall
    Assert-AesCliTest ($confirmedCode -eq 3010 -and $script:resourceCalls -eq 1 -and $script:mutationCalls -eq 1) '确认无备份后没有继续安排替换。'
    Assert-AesCliTest $script:lastMutationAllowNoOriginalBackup '无备份确认没有传递到事务调用。'

    $script:fakeState = @{ Supported = $true; Status = 'ExternalDrift'; InstallationMode = 'Unknown'; BackupExists = $true; BackupValid = $true; WindowsVersion = '10.0'; Build = 22631; Architecture = 'x64' }
    $script:resourceCalls = 0
    $script:mutationCalls = 0
    $script:consentCalls = 0
    $driftInstallCode = Invoke-AesCliInstall
    Assert-AesCliTest ($driftInstallCode -eq 3010 -and $script:resourceCalls -eq 1 -and $script:mutationCalls -eq 1) '有有效备份的 ExternalDrift 仍被 CLI 阻止。'
    Assert-AesCliTest ($script:consentCalls -eq 0 -and -not $script:lastMutationAllowNoOriginalBackup) '有有效备份的 ExternalDrift 错误要求无备份确认。'

    $script:fakeState = @{ Supported = $true; Status = 'NoTrustedOriginalBackup'; InstallationMode = 'Unknown'; BackupExists = $false; BackupValid = $false; WindowsVersion = '10.0'; Build = 22631; Architecture = 'x64' }
    $script:mutationCalls = 0
    $restoreCode = Invoke-AesCliRestore
    Assert-AesCliTest ($restoreCode -eq 1 -and $script:mutationCalls -eq 0) '没有有效备份时 restore 没有在 CLI 前置检查中拒绝。'

    $script:fakeState.Status = 'Original'
    Assert-AesCliTest ((Invoke-AesCliRestore) -eq 0 -and $script:mutationCalls -eq 0) '原生字体无需备份和提权即可确认已恢复。'

    $script:fakeState = @{ Supported = $true; Status = 'Finalizing'; BackupValid = $true; Reason = 'finalizer active' }
    Assert-AesCliTest ((Invoke-AesCliInstall) -eq 1 -and (Invoke-AesCliRestore) -eq 1 -and (Invoke-AesCliCancel) -eq 1 -and $script:mutationCalls -eq 0) '收尾期间仍允许 CLI 变更。'
    $script:fakeState.Status = 'Cancelling'
    Assert-AesCliTest ((Invoke-AesCliInstall) -eq 1 -and (Invoke-AesCliRestore) -eq 1 -and $script:mutationCalls -eq 0) '取消重试期间仍允许 CLI 替换或恢复。'
    $null = Invoke-AesCliCancel
    Assert-AesCliTest ($script:mutationCalls -eq 1) '取消重试没有进入 CLI 事务。'

    function Test-AesAdministrator { return $true }
    function Import-AesCliTransaction { }
    function Undo-AesPendingOperation { return @{ Status = 'Cancelled'; Reason = '' } }
    $script:fakeState = @{ Supported = $true; Status = 'ExternalDrift'; BackupExists = $true; BackupValid = $true; InstallationMode = 'Unknown' }
    $cancelOutcome = Invoke-AesCliMutationCore -Action 'Cancel'
    Assert-AesCliTest ([int]$cancelOutcome.ExitCode -eq 0) '成功取消后仍被 ExternalDrift 状态误报为失败。'

    $failure = Get-AesCliMutationFailure -CoreResult @(@{ Status = 'Failed'; Reason = '具体队列错误' })
    Assert-AesCliTest ($failure -eq '具体队列错误') '事务具体错误被吞掉。'
    $confirmationFailure = Get-AesCliMutationFailure -CoreResult @(@{ Status = 'ConfirmationRequired'; Reason = '需要明确确认。' })
    Assert-AesCliTest ($confirmationFailure -match '未执行系统字体替换' -and $confirmationFailure -match '--allow-no-original-backup') 'ConfirmationRequired 没有明确表示未修改系统或给出同意路径。'
    $verifyMessage = Get-AesCliVerifyMessage -Verification @{ VerificationPassed = $true } -State @{ Status = 'Installed'; InstallationMode = 'Pinned' }
    Assert-AesCliTest ($verifyMessage -match '未执行实际表情绘制验收') 'verify 对实际绘制能力作出了夸大表述。'
    $noBackupVerifyMessage = Get-AesCliVerifyMessage -Verification @{ VerificationPassed = $true } -State @{ Status = 'Installed'; InstallationMode = 'Pinned'; BackupValid = $false }
    Assert-AesCliTest ($noBackupVerifyMessage -match '没有有效的 Windows 原始字体备份' -and $noBackupVerifyMessage -match '无法由本程序恢复') 'verify 没有诚实说明已安装字体缺少原始备份。'

    $arguments = @(Get-AesCliElevationArguments -Action 'Install' -FontPath $fontPath)
    Assert-AesCliTest ($arguments -notcontains '-DataRoot') '向管理员子进程传递了可选的结果目录。'
    Assert-AesCliTest ($arguments -contains $fontPath) '带空格的字体路径没有原样传递给提权子进程。'
    $quoted = (($arguments | ForEach-Object { ConvertTo-AesCommandLineArgument -Value $_ }) -join ' ')
    Assert-AesCliTest ($quoted -match [regex]::Escape('"' + $fontPath + '"')) '带中文和空格的字体路径没有正确命令行引用。'
    $consentArguments = @(Get-AesCliElevationArguments -Action 'Install' -FontPath $fontPath -AllowNoOriginalBackup)
    Assert-AesCliTest ($consentArguments -contains '-AllowNoOriginalBackup') '无备份同意没有传递到 UAC 子进程参数。'
    Assert-AesCliTest ([bool](Resolve-AesCliOptions -Arguments @('--allow-no-original-backup') -Command 'install').AllowNoOriginalBackup) '非交互无备份选项没有被识别。'
    $invalidOptionRejected = $false
    try { Resolve-AesCliOptions -Arguments @('--unknown') -Command 'install' | Out-Null } catch { $invalidOptionRejected = $true }
    Assert-AesCliTest $invalidOptionRejected '未知 CLI 选项没有被拒绝。'

    $workerScript = Join-Path $fixtureRoot '回执 子进程.ps1'
    Copy-Item -LiteralPath (Join-Path $packageRoot 'lib\Common.ps1') -Destination $fixtureRoot
    [IO.File]::WriteAllText($workerScript, @'
param($RunId, $ReceiptId, $ResponseAction = 'Install', [switch]$WrongExit, [switch]$WrongId, [switch]$NoReceipt)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
if ($NoReceipt) { exit 1 }
if ($WrongId) { $RunId = [guid]::NewGuid().ToString('N') }
$code = Invoke-AesReceiptWorker -Action $ResponseAction -RunId $RunId -ReceiptId $ReceiptId -Mutation {
    return @{ ExitCode = 3010; Message = '替换已安排'; State = @{ Status = 'PendingInstall' } }
}
if ($WrongExit) { exit 0 }
exit $code
'@, [Text.UTF8Encoding]::new($true))

    $script:denyUac = $false
    function Start-AesRunAsProcess {
        param($Info)
        if ($script:denyUac) { throw [ComponentModel.Win32Exception]::new(1223) }
        if ($Info.Verb -ne 'runas') { throw '生产进程缺少提权请求。' }
        $Info.UseShellExecute = $false
        $Info.Verb = ''
        $Info.CreateNoWindow = $true
        return [Diagnostics.Process]::Start($Info)
    }
    $result = Invoke-AesElevationReceipt -ScriptPath $workerScript -Arguments @('-ResponseAction', 'Install') -Action Install -RunId ([guid]::NewGuid().ToString('N'))
    Assert-AesCliTest ($result.ExitCode -eq 3010 -and $result.Message -eq '替换已安排' -and $result.State.Status -eq 'PendingInstall') '单向 UTF-8 回执丢失了中文、退出码或事务状态。'
    foreach ($badArgs in @(@('-ResponseAction', 'Restore'), @('-ResponseAction', 'Install', '-WrongExit'), @('-ResponseAction', 'Install', '-WrongId'))) {
        $mismatchRejected = $false
        try { $null = Invoke-AesElevationReceipt -ScriptPath $workerScript -Arguments $badArgs -Action Install -RunId ([guid]::NewGuid().ToString('N')) }
        catch { $mismatchRejected = $_.Exception.Message -match '回执与本次请求不一致' }
        Assert-AesCliTest $mismatchRejected '操作、退出码或运行编号不一致的回执被接受。'
    }
    $missingReceiptRejected = $false
    try { $null = Invoke-AesElevationReceipt -ScriptPath $workerScript -Arguments @('-NoReceipt') -Action Install -RunId ([guid]::NewGuid().ToString('N')) }
    catch { $missingReceiptRejected = $_.Exception.Message -match '未返回本次操作的回执' }
    Assert-AesCliTest $missingReceiptRejected '无回执的管理员进程结束后没有报告失败。'
    $script:denyUac = $true
    $uac = Invoke-AesElevationReceipt -ScriptPath $workerScript -Arguments @('-ResponseAction', 'Install') -Action Install -RunId ([guid]::NewGuid().ToString('N'))
    Assert-AesCliTest ($uac.ExitCode -eq 1223 -and $uac.Message -match '未修改系统字体') '拒绝 UAC 没有保留退出码和中文说明。'

    $cmdText = [IO.File]::ReadAllText((Join-Path $packageRoot 'aes.cmd'), [Text.Encoding]::ASCII)
    $cliText = [IO.File]::ReadAllText($cliPath, [Text.Encoding]::UTF8)
    Assert-AesCliTest ($cmdText -match 'DisableDelayedExpansion') '启动器没有关闭延迟展开。'
    Assert-AesCliTest ($cmdText -match 'Sysnative') '启动器没有处理 32 位 cmd 到 x64 PowerShell 的路径。'
    Assert-AesCliTest ($cmdText -match 'pause') '无参数双击启动器没有保留结果窗口。'
    Assert-AesCliTest ($cmdText -match 'Exit code:' -and $cmdText -notmatch '退出码') '启动器退出提示没有保持 ASCII。'
    Assert-AesCliTest ($cliText -notmatch '已验证备份存在') 'CLI status 仅凭 BackupExists 宣称备份已验证。'
    $invalidOptionOutput = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $cliPath help '--unknown-option' 2>&1)
    Assert-AesCliTest ($LASTEXITCODE -eq 1 -and ($invalidOptionOutput -join "`n") -match '未知或不支持的 CLI 选项') '未知双短横线选项没有在入口处被拒绝。'

    # Exercise the real CMD launcher from a path that includes Chinese, a
    # space, and !.  Both actions are read-only.  The copied subset mirrors
    # the portable CLI layout without downloading or changing system state.
    $portableRoot = Join-Path $fixtureRoot '中文 空格! CLI'
    [IO.Directory]::CreateDirectory((Join-Path $portableRoot 'lib')) | Out-Null
    foreach ($name in @('AppleEmojiSwitcher.Cli.ps1', 'aes.cmd', 'fonts.lock.json')) {
        Copy-Item -LiteralPath (Join-Path $packageRoot $name) -Destination (Join-Path $portableRoot $name) -Force
    }
    foreach ($name in @('Common.ps1', 'SystemTransaction.psm1', 'NativeTransaction.cs', 'Finalize-Transaction.ps1')) {
        Copy-Item -LiteralPath (Join-Path $packageRoot ('lib\' + $name)) -Destination (Join-Path $portableRoot ('lib\' + $name)) -Force
    }
    $portableCmd = Join-Path $portableRoot 'aes.cmd'
    $helpOutput = @(& $env:ComSpec /d /c $portableCmd help 2>&1)
    Assert-AesCliTest ($LASTEXITCODE -eq 0 -and ($helpOutput -join "`n") -match 'AppleEmojiSwitcher') '中文空格感叹号路径下的 aes.cmd help 失败。'
    $statusOutput = @(& $env:ComSpec /d /c $portableCmd status 2>&1)
    Assert-AesCliTest ($LASTEXITCODE -eq 0 -and ($statusOutput -join "`n") -match '状态：') '中文空格感叹号路径下的 aes.cmd status 失败。'

    Write-Output 'PASS CLI: command/menu routing, exit codes, fixed-font validation, GUI-mode no-download boundary, error propagation, UAC result contract, reparse-point rejection, Unicode/space quoting, real CMD help/status, and verify wording.'
}
finally {
    $env:LOCALAPPDATA = $originalLocalAppData
    if (Test-Path -LiteralPath $fixtureRoot -PathType Container) {
        $expected = [IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) $fixtureName))
        if ([IO.Path]::GetFullPath($fixtureRoot).Equals($expected, [StringComparison]::OrdinalIgnoreCase) -and $fixtureName -match '^AesCliFixture-[a-f0-9]{32}$') {
            Remove-Item -LiteralPath $fixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
