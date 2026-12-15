[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command = 'Menu',
    [ValidateSet('Install', 'Restore', 'Cancel')]
    [string]$ElevatedAction,
    [string]$RunId,
    [string]$ReceiptId,
    [string]$FontPath,
    [switch]$AllowNoOriginalBackup,
    [Parameter(ValueFromRemainingArguments = $true)]
    [object[]]$RemainingArguments
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:AesCliPackageRoot = [IO.Path]::GetFullPath($PSScriptRoot)
$script:AesCliScriptPath = [IO.Path]::GetFullPath($MyInvocation.MyCommand.Definition)
$script:AesCliDataRoot = $null
$script:AesCliLogPath = $null
$script:AesCliAllowNoOriginalBackup = [bool]$AllowNoOriginalBackup

$commonPath = Join-Path $script:AesCliPackageRoot 'lib\Common.ps1'
if (Test-Path -LiteralPath $commonPath -PathType Leaf) {
    # Keep the common functions in this script scope.  Dot-sourcing from an
    # initializer function would discard them when that function returns.
    . $commonPath
}

function Get-AesCliValue {
    param($InputObject, [Parameter(Mandatory = $true)][string]$Name, $Default = $null)

    $shared = Get-Command -Name 'Get-AesProperty' -CommandType Function -ErrorAction SilentlyContinue
    if ($null -ne $shared) {
        $value = Get-AesProperty -InputObject $InputObject -Name $Name
        if ($null -ne $value) { return $value }
        return $Default
    }
    if ($null -eq $InputObject) { return $Default }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { return $InputObject[$Name] }
        return $Default
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -ne $property) { return $property.Value }
    return $Default
}

function Get-AesCliDataRoot {
    $localAppData = [IO.Path]::GetFullPath((Get-AesLocalAppDataRoot))
    return [IO.Path]::GetFullPath((Join-Path $localAppData 'AppleEmojiSwitcher\cli'))
}

function Assert-AesCliNoReparsePoint {
    param([Parameter(Mandatory = $true)][string]$Path)

    # Caller logs stay within the CLI data directory.
    $current = [IO.Path]::GetFullPath($Path)
    while (-not [string]::IsNullOrWhiteSpace($current)) {
        if ([IO.File]::Exists($current) -or [IO.Directory]::Exists($current)) {
            $attributes = [IO.File]::GetAttributes($current)
            if (($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw ('CLI 数据路径包含重解析点，已拒绝写入：{0}' -f $current)
            }
        }
        $parent = [IO.Directory]::GetParent($current)
        if ($null -eq $parent -or $parent.FullName.Equals($current, [StringComparison]::OrdinalIgnoreCase)) { break }
        $current = $parent.FullName
    }
}

function Assert-AesCliDirectChildPath {
    param(
        [Parameter(Mandatory = $true)][string]$Parent,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Label
    )
    $parentFull = [IO.Path]::GetFullPath($Parent).TrimEnd('\')
    $pathFull = [IO.Path]::GetFullPath($Path)
    $pathParent = [IO.Directory]::GetParent($pathFull)
    if ($null -eq $pathParent -or -not $pathFull.StartsWith($parentFull + '\', [StringComparison]::OrdinalIgnoreCase) -or -not $pathParent.FullName.Equals($parentFull, [StringComparison]::OrdinalIgnoreCase)) {
        throw ('不安全的 CLI {0} 路径：{1}' -f $Label, $pathFull)
    }
    Assert-AesCliNoReparsePoint -Path $pathFull
    return $pathFull
}

function Initialize-AesCliDirectories {
    if ([string]::IsNullOrWhiteSpace($script:AesCliDataRoot)) {
        $script:AesCliDataRoot = Get-AesCliDataRoot
    }
    $script:AesCliDataRoot = [IO.Path]::GetFullPath($script:AesCliDataRoot)
    Assert-AesCliNoReparsePoint -Path $script:AesCliDataRoot
    [IO.Directory]::CreateDirectory($script:AesCliDataRoot) | Out-Null
    Assert-AesCliNoReparsePoint -Path $script:AesCliDataRoot
    $logs = Assert-AesCliDirectChildPath -Parent $script:AesCliDataRoot -Path (Join-Path $script:AesCliDataRoot 'logs') -Label 'logs'
    [IO.Directory]::CreateDirectory($logs) | Out-Null
}

function Get-AesCliLogPath {
    param([Parameter(Mandatory = $true)][string]$Action)

    Initialize-AesCliDirectories
    $safeAction = $Action.ToLowerInvariant() -replace '[^a-z0-9_-]', '_'
    return (Join-Path (Join-Path $script:AesCliDataRoot 'logs') ('{0}-{1}.log' -f [DateTime]::Now.ToString('yyyyMMdd-HHmmss-fff'), $safeAction))
}

function Write-AesCliLog {
    param([Parameter(Mandatory = $true)][string]$Message, [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO')

    if ([string]::IsNullOrWhiteSpace($script:AesCliLogPath)) { return }
    Initialize-AesCliDirectories
    $logRoot = Assert-AesCliDirectChildPath -Parent $script:AesCliDataRoot -Path (Join-Path $script:AesCliDataRoot 'logs') -Label 'logs'
    $logPath = Assert-AesCliDirectChildPath -Parent $logRoot -Path $script:AesCliLogPath -Label 'log file'
    $line = '[{0}] [{1}] {2}{3}' -f [DateTime]::UtcNow.ToString('o'), $Level, $Message, [Environment]::NewLine
    [IO.File]::AppendAllText($logPath, $line, (New-Object System.Text.UTF8Encoding($false)))
}

function Write-AesCliInfo {
    param([Parameter(Mandatory = $true)][string]$Message)
    Write-Host ('[信息] ' + $Message)
    Write-AesCliLog -Message $Message
}

function Write-AesCliWarning {
    param([Parameter(Mandatory = $true)][string]$Message)
    Write-Host ('[提示] ' + $Message) -ForegroundColor Yellow
    Write-AesCliLog -Message $Message -Level 'WARN'
}

function Write-AesCliError {
    param([Parameter(Mandatory = $true)][string]$Message)
    Write-Host ('[错误] ' + $Message) -ForegroundColor Red
    Write-AesCliLog -Message $Message -Level 'ERROR'
}

function Import-AesCliTransaction {
    $modulePath = Join-Path $script:AesCliPackageRoot 'lib\SystemTransaction.psm1'
    if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
        throw ('缺少系统事务模块：{0}' -f $modulePath)
    }
    Import-Module -Name $modulePath -Force -DisableNameChecking -ErrorAction Stop | Out-Null
}

function Get-AesCliSystemState {
    Import-AesCliTransaction
    $result = @(Get-AesSystemState)
    if ($result.Count -eq 0) { throw '系统事务模块未返回状态。' }
    return $result[$result.Count - 1]
}

function Test-AesCliPendingState {
    param($State)
    $policy = Get-AesOperationPolicy $State -Cli
    return ($policy.Pending -or (-not $policy.Finalizing -and -not $policy.RetryCancel -and [bool](Get-AesCliValue $State 'RestartRequired' $false)))
}

function Get-AesCliStateExitCode {
    param($State)
    if (Test-AesCliPendingState -State $State) { return 3010 }
    $status = [string](Get-AesCliValue -InputObject $State -Name 'Status')
    if ($status -eq 'Cancelling' -or $status -match '(?i)failed|denied|unsupported|error|drift|corrupt|interrupted|notapplied|confirmationrequired') { return 1 }
    return 0
}

function Get-AesCliStateLabel {
    param($State)
    $status = [string](Get-AesCliValue -InputObject $State -Name 'Status' 'Unknown')
    switch -Regex ($status) {
        '^Original$' { return '原生字体' }
        '^OriginalWithBackup$' { return '原生字体（已保存备份）' }
        '^PendingInstall$' { return '待重启替换' }
        '^PendingRestore$' { return '待重启恢复' }
        '^Finalizing$' { return '正在收尾' }
        '^Cancelling$' { return '需要重试取消' }
        '^VerificationFailed$' { return '文件或权限核验未通过' }
        '^Installed$' { return '已安装替换字体' }
        '^Cancelled$' { return '已取消待重启操作' }
        '^NoPendingOperation$' { return '没有待重启操作' }
        '^Unsupported$' { return '系统不受支持' }
        '^ExternalDrift$' { return '检测到外部字体改动' }
        '^(NoTrustedOriginalBackup|BackupSkipped)$' { return '没有可信的原始字体备份' }
        '^(BackupCorrupt|MissingOriginalBackup)$' { return '原始字体备份不可用' }
        '^ConfirmationRequired$' { return '需要确认后才能继续' }
        default { return $status }
    }
}

function Test-AesCliBackupValid {
    param($State)

    # BackupExists only says that bytes or metadata are present.  Restore and
    # the no-backup install policy must use the independently verified flag.
    return [bool](Get-AesCliValue -InputObject $State -Name 'BackupValid' $false)
}

function Get-AesCliNoBackupWarning {
    param($State)
    return (Get-AesOperationPolicy $State -Cli).Warning
}

function Get-AesCliBackupDisplay {
    param($State)

    if (Test-AesCliBackupValid -State $State) { return '存在且已验证，可用于恢复' }
    if ([bool](Get-AesCliValue -InputObject $State -Name 'BackupExists' $false)) { return '资料存在但未通过验证，不可用于恢复' }
    return '不存在，无法由本程序恢复原生字体'
}

function Get-AesCliExternalDriftDetails {
    param($State)

    $status = [string](Get-AesCliValue -InputObject $State -Name 'Status' '')
    if ($status -notin @('ExternalDrift', 'NoTrustedOriginalBackup', 'BackupSkipped', 'BackupCorrupt', 'MissingOriginalBackup')) {
        return ''
    }
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $fields = @(
        @{ Name = 'CurrentFont'; Label = '实际字体路径' }
        @{ Name = 'CurrentHash'; Label = '实际字体 SHA-256' }
        @{ Name = 'OriginalHash'; Label = '原始备份 SHA-256' }
        @{ Name = 'RecordedOutputHash'; Label = '记录输出 SHA-256' }
        @{ Name = 'FontRegistryValue'; Label = '字体注册值' }
        @{ Name = 'FontOwner'; Label = '字体所有者' }
        @{ Name = 'DiagnosticCode'; Label = '诊断码' }
        @{ Name = 'BackupPath'; Label = '原始备份路径' }
    )
    foreach ($field in $fields) {
        $value = [string](Get-AesCliValue -InputObject $State -Name $field.Name '')
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            $lines.Add(('{0}：{1}' -f $field.Label, $value))
        }
    }
    $reason = [string](Get-AesCliValue -InputObject $State -Name 'Reason' '')
    if (-not [string]::IsNullOrWhiteSpace($reason)) {
        $lines.Add(('原因：{0}' -f $reason))
    }
    if (Test-AesCliBackupValid -State $State) {
        $lines.Add('原始备份已验证；请勿删除原始备份。如遇 Windows 更新或其他工具修改，请保留以上诊断输出。')
    } else {
        $lines.Add('没有有效的原始字体备份；恢复原生字体前必须先取得可信备份。请确认后才可继续替换。')
    }
    return ($lines -join [Environment]::NewLine)
}

function Show-AesCliState {
    param($State)
    if ($null -eq $State) {
        Write-AesCliWarning '没有可显示的系统状态。'
        return
    }
    $system = '{0}，Build {1}，{2}' -f (Get-AesCliValue $State 'WindowsVersion' 'Windows'), (Get-AesCliValue $State 'Build' '?'), (Get-AesCliValue $State 'Architecture' '?')
    $mode = [string](Get-AesCliValue $State 'InstallationMode' 'Unknown')
    Write-Host ('系统：{0}' -f $system)
    Write-Host ('状态：{0}' -f (Get-AesCliStateLabel -State $State))
    Write-Host ('安装模式：{0}' -f $mode)
    Write-Host ('备份：{0}' -f (Get-AesCliBackupDisplay -State $State))
    $backupStatus = [string](Get-AesCliValue $State 'BackupStatus' '')
    if (-not [string]::IsNullOrWhiteSpace($backupStatus)) { Write-Host ('备份状态：{0}' -f $backupStatus) }
    $backupReason = [string](Get-AesCliValue $State 'BackupReason' '')
    if (-not [string]::IsNullOrWhiteSpace($backupReason)) { Write-Host ('备份说明：{0}' -f $backupReason) }
    if (-not (Test-AesCliBackupValid -State $State)) {
        Write-Host ('警告：{0}' -f (Get-AesCliNoBackupWarning -State $State)) -ForegroundColor Yellow
    }
    $reason = [string](Get-AesCliValue $State 'Reason' '')
    if (-not [string]::IsNullOrWhiteSpace($reason)) { Write-Host ('说明：{0}' -f $reason) }
    $diagnostics = Get-AesCliExternalDriftDetails -State $State
    if (-not [string]::IsNullOrWhiteSpace($diagnostics)) {
        Write-Host ('诊断详情：' + [Environment]::NewLine + $diagnostics)
    }
}

function Assert-AesCliSupportedState {
    param($State)
    if (-not [bool](Get-AesCliValue -InputObject $State -Name 'Supported' $false)) {
        $reason = [string](Get-AesCliValue -InputObject $State -Name 'Reason' '当前系统不受支持。')
        if ([string]::IsNullOrWhiteSpace($reason)) { $reason = '当前系统不受支持。' }
        throw $reason
    }
}

function Get-AesCliInstallDecision {
    param($State)
    $status = [string](Get-AesCliValue -InputObject $State -Name 'Status')
    $mode = [string](Get-AesCliValue -InputObject $State -Name 'InstallationMode' 'Unknown')
    $policy = Get-AesOperationPolicy $State -Cli
    if ($policy.Finalizing) { return @{ Kind = 'Blocked'; Message = '上次字体操作正在收尾，请稍后重试。' } }
    if ($policy.RetryCancel) { return @{ Kind = 'Blocked'; Message = '上次取消尚未完成，请先重试取消。' } }
    if (Test-AesCliPendingState -State $State) {
        if ($mode -eq 'Pinned') { return @{ Kind = 'AlreadyPending'; Message = '极简苹果字体已安排，重启后生效；不会重复排队或下载。' } }
        return @{ Kind = 'AlreadyPending'; Message = '当前已有本工具待重启操作。请先重启，或先取消后恢复原生字体并重启，再切换模式；不会下载或重复排队。' }
    }
    if ($status -eq 'Installed') {
        if ($mode -eq 'Pinned') {
            if (Test-AesCliBackupValid -State $State) { return @{ Kind = 'AlreadyInstalled'; Message = '极简苹果字体已经安装；不会重复下载或排队。' } }
            return @{ Kind = 'AlreadyInstalled'; Message = '极简苹果字体已经安装；但没有有效的 Windows 原始字体备份，无法由本程序恢复原生字体，不会重复下载或排队。' }
        }
        if (-not (Test-AesCliBackupValid -State $State)) { return @{ Kind = 'AlreadyInstalled'; Message = '当前已安装完整模式字体，但没有有效的 Windows 原始字体备份，无法由本程序恢复原生字体；不会重复下载或排队。' } }
        return @{ Kind = 'AlreadyInstalled'; Message = '当前已安装完整模式字体。请先执行 restore 并重启，再安装极简模式；不会下载或重复排队。' }
    }
    if ($policy.CanApply) {
        return @{ Kind = 'Eligible'; Message = ''; Warning = $policy.Warning; NeedsConfirmation = $policy.NeedsConfirmation }
    }
    return @{ Kind = 'Blocked'; Message = ('当前状态“{0}”不适合安排替换：{1}' -f $status, [string](Get-AesCliValue $State 'Reason' '请先处理状态后再试。')) }
}

function Assert-AesCliPinnedFont {
    param(
        [Parameter(Mandatory = $true)][string]$FontPath,
        [Parameter(Mandatory = $true)]$PinnedSpec
    )
    $path = [IO.Path]::GetFullPath($FontPath)
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw ('固定苹果字体不存在：{0}' -f $path) }
    if ([IO.Path]::GetExtension($path).ToLowerInvariant() -ne '.ttf') { throw '固定苹果字体不是 .ttf 文件。' }
    $expectedHash = ([string](Get-AesCliValue $PinnedSpec 'sha256' (Get-AesCliValue $PinnedSpec 'Sha256' ''))).ToLowerInvariant()
    $expectedSize = Get-AesCliValue $PinnedSpec 'size' (Get-AesCliValue $PinnedSpec 'Size' $null)
    if ($expectedHash -notmatch '^[a-f0-9]{64}$' -or $null -eq $expectedSize) { throw '固定字体规范缺少 SHA-256 或大小。' }
    $actualSize = [int64]([IO.FileInfo]$path).Length
    if ($actualSize -ne [int64]$expectedSize) { throw ('固定苹果字体大小不匹配：预期 {0}，实际 {1}。' -f $expectedSize, $actualSize) }
    $actualHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
    if ($actualHash -ne $expectedHash) { throw '固定苹果字体 SHA-256 不匹配。' }
    return $path
}

function Get-AesCliMutationFailure {
    param($CoreResult)
    foreach ($item in @($CoreResult)) {
        $status = [string](Get-AesCliValue $item 'Status' '')
        if ($status -eq 'Finalizing') { return '上次字体操作正在收尾，请稍后重试。' }
        if ($status -eq 'Cancelling') { return '取消尚未完成，请重试取消。' }
        if ($status -match '(?i)failed|denied|unsupported|error|drift|corrupt|interrupted|confirmationrequired') {
            $reason = [string](Get-AesCliValue $item 'Reason' '')
            if ([string]::IsNullOrWhiteSpace($reason)) { $reason = '系统事务返回失败状态。' }
            if ($status -match '(?i)confirmationrequired') {
                return ($reason + ' 未执行系统字体替换；请在交互式 CLI 中确认，或显式使用 --allow-no-original-backup。')
            }
            return $reason
        }
    }
    return $null
}

function Get-AesCliMutationMessage {
    param([Parameter(Mandatory = $true)][string]$Action, $State)
    if (Test-AesCliPendingState -State $State) {
        if ($Action -eq 'Restore') { return '恢复原生字体已安排。保存工作后重启电脑即可生效。' }
        if ($Action -eq 'Install') { return '极简苹果字体替换已安排。保存工作后重启电脑即可生效。' }
        return '待重启操作仍存在；重启后再验证。'
    }
    $status = [string](Get-AesCliValue $State 'Status' '')
    if ($Action -eq 'Cancel' -and $status -in @('Cancelled', 'NoPendingOperation', 'Original', 'OriginalWithBackup', 'NoTrustedOriginalBackup', 'BackupSkipped', 'BackupCorrupt', 'MissingOriginalBackup', 'ExternalDrift')) { return '本工具的待重启操作已取消，或当前没有可取消的操作。' }
    if ($Action -eq 'Restore' -and $status -match '(?i)^original') { return '原生字体状态已确认。' }
    if ($Action -eq 'Install' -and $status -eq 'Installed') { return '极简苹果字体状态已确认。' }
    return ('系统事务完成，当前状态：{0}。' -f (Get-AesCliStateLabel -State $State))
}

function Invoke-AesCliMutationCore {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('Install', 'Restore', 'Cancel')][string]$Action,
        [string]$FontPath,
        [switch]$AllowNoOriginalBackup
    )
    if (-not (Test-AesAdministrator)) { throw '系统变更必须在管理员进程中执行。' }
    Import-AesCliTransaction
    $coreResult = $null
    switch ($Action) {
        'Install' {
            if ([string]::IsNullOrWhiteSpace($FontPath)) { throw '极简安装缺少已校验的固定苹果字体。' }
            $coreResult = @(Install-AesFont -FontPath $FontPath -PinnedApple -AllowNoOriginalBackup:$AllowNoOriginalBackup)
        }
        'Restore' { $coreResult = @(Restore-AesFont) }
        'Cancel' { $coreResult = @(Undo-AesPendingOperation) }
    }
    $failure = Get-AesCliMutationFailure -CoreResult $coreResult
    $state = Get-AesCliSystemState
    if (-not [string]::IsNullOrWhiteSpace($failure)) {
        return @{ ExitCode = 1; Message = $failure; State = $state }
    }
    # A successful cancel is an operation result.  The post-cancel idle state
    # may still carry a diagnostic such as ExternalDrift; that warning must not
    # turn an otherwise completed cancellation into a false transaction
    # failure.  Actual core failures were handled above.
    $exitCode = if ($Action -eq 'Cancel') { 0 } else { Get-AesCliStateExitCode -State $state }
    return @{ ExitCode = $exitCode; Message = (Get-AesCliMutationMessage -Action $Action -State $state); State = $state }
}

function Get-AesCliElevationArguments {
    param(
        [Parameter(Mandatory = $true)][string]$Action,
        [string]$FontPath,
        [switch]$AllowNoOriginalBackup
    )
    $values = @('-Command', 'Elevated', '-ElevatedAction', $Action)
    if ($Action -eq 'Install') { $values += @('-FontPath', $FontPath) }
    if ($AllowNoOriginalBackup) { $values += '-AllowNoOriginalBackup' }
    return $values
}

function Invoke-AesCliMutation {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('Install', 'Restore', 'Cancel')][string]$Action,
        [string]$FontPath,
        [switch]$AllowNoOriginalBackup
    )
    if (Test-AesAdministrator) {
        return (Invoke-AesCliMutationCore -Action $Action -FontPath $FontPath -AllowNoOriginalBackup:$AllowNoOriginalBackup)
    }
    Write-AesCliInfo '等待系统变更所需的管理员授权。'
    $arguments = Get-AesCliElevationArguments -Action $Action -FontPath $FontPath -AllowNoOriginalBackup:$AllowNoOriginalBackup
    $outcome = Invoke-AesElevationReceipt -ScriptPath $script:AesCliScriptPath -Arguments $arguments -Action $Action -RunId ([guid]::NewGuid().ToString('N'))
    $detail = Get-AesProperty $outcome 'Detail'
    if ($detail) { Write-AesCliLog -Message $detail -Level ERROR }
    return $outcome
}

function Read-AesCliNoBackupConsent {
    param(
        [Parameter(Mandatory = $true)]$State,
        [string]$Warning
    )

    if ([string]::IsNullOrWhiteSpace($Warning)) { $Warning = Get-AesCliNoBackupWarning -State $State }
    Write-AesCliWarning $Warning
    Write-AesCliWarning '如果可信原始备份创建失败，本次替换可能无法由本程序自动恢复原生字体。输入 Y/是/确认 才会继续；其他输入均取消。'
    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        Write-AesCliError '当前输入或输出已重定向，无法取得安全的交互式确认；未修改系统字体。请显式使用 --allow-no-original-backup 表示非交互同意。'
        return $false
    }
    $answer = [Console]::In.ReadLine()
    if ($null -eq $answer) { return $false }
    return ($answer.Trim() -match '^(?i:y|yes|是|确认|继续)$')
}

function Invoke-AesCliInstall {
    param([switch]$AllowNoOriginalBackup)

    $state = Get-AesCliSystemState
    Show-AesCliState -State $state
    Assert-AesCliSupportedState -State $state
    $decision = Get-AesCliInstallDecision -State $state
    switch ([string]$decision.Kind) {
        'AlreadyPending' { Write-AesCliInfo $decision.Message; return 3010 }
        'AlreadyInstalled' { Write-AesCliInfo $decision.Message; return 0 }
        'Blocked' { Write-AesCliError $decision.Message; return 1 }
    }
    $backupConsent = [bool]$AllowNoOriginalBackup
    if ([bool](Get-AesCliValue $decision 'NeedsConfirmation' $false)) {
        if (-not $backupConsent) {
            $backupConsent = Read-AesCliNoBackupConsent -State $state -Warning ([string](Get-AesCliValue $decision 'Warning' ''))
            if (-not $backupConsent) {
                Write-AesCliInfo '已取消安装；没有下载资源，也没有修改系统字体。'
                return 1223
            }
        } else {
            Write-AesCliWarning ([string]$decision.Warning)
        }
    } elseif (-not [string]::IsNullOrWhiteSpace([string](Get-AesCliValue $decision 'Warning' ''))) {
        Write-AesCliWarning ([string]$decision.Warning)
    }
    Write-AesCliInfo '准备固定版本的苹果原版字体（约 245 MiB）；不会下载 Python、Unicode 数据或渲染组件。'
    $cacheRoot = [IO.Path]::GetFullPath((Join-Path (Get-AesLocalAppDataRoot) 'AppleEmojiSwitcher\cache'))
    $progress = {
        param($event)
        $message = [string](Get-AesCliValue $event 'Message' '')
        if (-not [string]::IsNullOrWhiteSpace($message)) { Write-AesCliInfo $message }
    }.GetNewClosure()
    $resources = Initialize-AesFontResource -PackageRoot $script:AesCliPackageRoot -CacheRoot $cacheRoot -Progress $progress
    $fontPath = Assert-AesCliPinnedFont -FontPath ([string](Get-AesCliValue $resources 'AppleFont')) -PinnedSpec (Get-AesPinnedFontSpec -PackageRoot $script:AesCliPackageRoot)
    $outcome = Invoke-AesCliMutation -Action 'Install' -FontPath $fontPath -AllowNoOriginalBackup:$backupConsent
    $message = [string](Get-AesCliValue $outcome 'Message' '')
    if ([int](Get-AesCliValue $outcome 'ExitCode' 1) -eq 1) { Write-AesCliError $message } else { Write-AesCliInfo $message }
    return [int](Get-AesCliValue $outcome 'ExitCode' 1)
}

function Invoke-AesCliRestore {
    $state = Get-AesCliSystemState
    Show-AesCliState -State $state
    Assert-AesCliSupportedState -State $state
    $policy = Get-AesOperationPolicy $state -Cli
    if ($policy.Finalizing) { Write-AesCliError '上次字体操作正在收尾，请稍后重试。'; return 1 }
    if ($policy.RetryCancel) { Write-AesCliError '上次取消尚未完成，请先重试取消。'; return 1 }
    if (Test-AesCliPendingState $state) { Write-AesCliInfo '已有字体操作等待重启。'; return 3010 }
    if ($state.Status -in @('Original', 'OriginalWithBackup')) { Write-AesCliInfo '当前使用 Windows 原生 Emoji 字体。'; return 0 }
    if (-not (Test-AesCliBackupValid -State $state)) {
        Write-AesCliError '没有有效的 Windows 原始字体备份，无法由本程序恢复原生字体。请先取得可信备份；本次未修改系统字体。'
        return 1
    }
    if (-not $policy.CanRestore) { Write-AesCliError '当前字体状态无法安排恢复。'; return 1 }
    $outcome = Invoke-AesCliMutation -Action 'Restore'
    $message = [string](Get-AesCliValue $outcome 'Message' '')
    if ([int](Get-AesCliValue $outcome 'ExitCode' 1) -eq 1) { Write-AesCliError $message } else { Write-AesCliInfo $message }
    return [int](Get-AesCliValue $outcome 'ExitCode' 1)
}

function Invoke-AesCliCancel {
    $state = Get-AesCliSystemState
    Assert-AesCliSupportedState $state
    $policy = Get-AesOperationPolicy $state -Cli
    if ($policy.Finalizing) { Write-AesCliError '上次字体操作正在收尾，请稍后重试。'; return 1 }
    # An explicit cancel also lets the transaction layer clean up its orphaned boot entries.
    $outcome = Invoke-AesCliMutation -Action 'Cancel'
    $message = [string](Get-AesCliValue $outcome 'Message' '')
    if ([int](Get-AesCliValue $outcome 'ExitCode' 1) -eq 1) { Write-AesCliError $message } else { Write-AesCliInfo $message }
    return [int](Get-AesCliValue $outcome 'ExitCode' 1)
}

function Invoke-AesCliStatus {
    $state = Get-AesCliSystemState
    Show-AesCliState -State $state
    return (Get-AesCliStateExitCode -State $state)
}

function Get-AesCliVerifyMessage {
    param($Verification, $State)
    if (Test-AesCliPendingState -State $State) { return '当前有待重启操作；重启后才能确认最终字体文件。' }
    $status = [string](Get-AesCliValue -InputObject $State -Name 'Status' '')
    if ($status -eq 'Finalizing') { return '上次字体操作正在收尾，完成后即可核验。' }
    if ($status -eq 'Cancelling') { return '上次取消尚未完成，请先重试取消。' }
    if ($status -eq 'ExternalDrift') {
        if (Test-AesCliBackupValid -State $State) {
            return '检测到外部字体改动，但原始备份有效；verify 只读核验文件、备份和权限，不会修改状态。请保留诊断输出。'
        }
        return '检测到外部字体改动且没有有效原始备份；verify 只读核验文件、备份和权限，不会修改状态。继续替换前需要明确确认，且本程序无法保证恢复 Windows 原始字体。'
    }
    if ($status -in @('NoTrustedOriginalBackup', 'BackupSkipped', 'BackupCorrupt', 'MissingOriginalBackup')) {
        return '当前没有可用于恢复的可信原始字体备份；verify 只读核验文件、备份和权限，不会修改状态。替换前需要明确确认。'
    }
    if ([bool](Get-AesCliValue $Verification 'VerificationPassed' $false)) {
        if (-not (Test-AesCliBackupValid -State $State)) { return '文件与权限状态校验通过，但没有有效的 Windows 原始字体备份，无法由本程序恢复原生字体；CLI 未执行实际表情绘制验收。' }
        return '文件、备份与权限状态校验通过；CLI 未执行实际表情绘制验收。'
    }
    $reason = [string](Get-AesCliValue $Verification 'VerificationReason' '')
    if ([string]::IsNullOrWhiteSpace($reason)) { $reason = '校验模块未确认当前字体状态。' }
    return ('文件、备份或权限状态校验未通过：{0}。CLI 未执行实际表情绘制验收。' -f $reason)
}

function Invoke-AesCliVerify {
    Import-AesCliTransaction
    $state = Verify-AesInstallation
    $message = Get-AesCliVerifyMessage -Verification $state -State $state
    if ($state.VerificationPassed) { Write-AesCliInfo $message } else { Write-AesCliWarning $message }
    Show-AesCliState -State $state
    if (Test-AesCliPendingState -State $state) { return 3010 }
    if (-not $state.VerificationPassed) { return 1 }
    return 0
}

function Show-AesCliHelp {
    Write-Host 'AppleEmojiSwitcher 极简 CLI'
    Write-Host '  aes.cmd install  下载固定苹果字体并安排重启替换'
    Write-Host '  aes.cmd install --allow-no-original-backup  非交互明确同意无可信原始备份时继续替换'
    Write-Host '  aes.cmd restore  安排恢复原生字体'
    Write-Host '  aes.cmd cancel   取消本工具待重启操作'
    Write-Host '  aes.cmd status   查看系统、模式、备份和待重启状态'
    Write-Host '  aes.cmd verify   核验文件、备份及权限（不检查实际绘制）'
    Write-Host '  aes.cmd help     显示本帮助'
    Write-Host '没有可信原始备份时，install 会先显示警告并要求交互确认；重定向输入不会被当作确认。'
    Write-Host '只有 install 可使用 --allow-no-original-backup；它不会伪造或覆盖原始备份。'
    Write-Host '无参数时显示中文数字菜单。系统修改会请求管理员权限，工具不会自动重启。'
}

function Resolve-AesCliMenuChoice {
    param([AllowNull()][string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return $null }
    switch ($Value.Trim()) {
        '1' { return 'Install' }
        '2' { return 'Restore' }
        '3' { return 'Cancel' }
        '4' { return 'Status' }
        '5' { return 'Verify' }
        '0' { return 'Exit' }
        default { return 'Invalid' }
    }
}

function Invoke-AesCliMenu {
    Write-Host 'AppleEmojiSwitcher 极简 CLI'
    Write-Host '1. 一键替换为固定苹果原版字体'
    Write-Host '2. 恢复 Windows 原生字体'
    Write-Host '3. 取消本工具待重启操作'
    Write-Host '4. 查看状态'
    Write-Host '5. 核验文件与事务状态'
    Write-Host '0. 退出'
    $choice = Resolve-AesCliMenuChoice -Value ([Console]::In.ReadLine())
    if ($null -eq $choice -or $choice -eq 'Exit') { return 0 }
    if ($choice -eq 'Invalid') { Write-AesCliError '请输入 0 到 5。'; return 1 }
    return (Invoke-AesCliCommand -RequestedCommand $choice)
}

function Resolve-AesCliCommand {
    param([AllowNull()][string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return 'Menu' }
    switch ($Value.Trim().ToLowerInvariant()) {
        'install' { return 'Install' }
        'restore' { return 'Restore' }
        'cancel' { return 'Cancel' }
        'status' { return 'Status' }
        'verify' { return 'Verify' }
        'help' { return 'Help' }
        'menu' { return 'Menu' }
        default { return $null }
    }
}

function Invoke-AesCliCommand {
    param(
        [AllowNull()][string]$RequestedCommand,
        [switch]$AllowNoOriginalBackup
    )
    $commandName = Resolve-AesCliCommand -Value $RequestedCommand
    if ($null -eq $commandName) { Write-AesCliError ('未知命令：{0}。使用 aes.cmd help 查看帮助。' -f $RequestedCommand); return 1 }
    if ($commandName -eq 'Menu') { return (Invoke-AesCliMenu) }
    if ($commandName -eq 'Help') { Show-AesCliHelp; return 0 }
    switch ($commandName) {
        'Install' { return (Invoke-AesCliInstall -AllowNoOriginalBackup:$AllowNoOriginalBackup) }
        'Restore' { return (Invoke-AesCliRestore) }
        'Cancel' { return (Invoke-AesCliCancel) }
        'Status' { return (Invoke-AesCliStatus) }
        'Verify' { return (Invoke-AesCliVerify) }
    }
    return 1
}

function Initialize-AesCliRuntime {
    $commonPath = Join-Path $script:AesCliPackageRoot 'lib\Common.ps1'
    if (-not (Test-Path -LiteralPath $commonPath -PathType Leaf)) { throw ('缺少共享公共模块：{0}' -f $commonPath) }
    if ($null -eq (Get-Command -Name 'Get-AesLocalAppDataRoot' -CommandType Function -ErrorAction SilentlyContinue)) {
        throw '共享公共模块未能加载。'
    }
    Initialize-AesPowerShellModules
}

function Resolve-AesCliOptions {
    param(
        [AllowNull()][object[]]$Arguments,
        [AllowNull()][string]$Command = 'Menu'
    )

    $allow = $false
    foreach ($raw in @($Arguments)) {
        if ($null -eq $raw -or [string]::IsNullOrWhiteSpace([string]$raw)) { continue }
        $value = ([string]$raw).Trim()
        if ($value -match '^(?i)--allow-no-original-backup$') {
            $allow = $true
            continue
        }
        throw ('未知或不支持的 CLI 选项：{0}' -f $value)
    }
    if ($allow -and ([string]$Command).ToLowerInvariant() -notin @('install', 'elevated')) {
        throw '--allow-no-original-backup 只能与 install 一起使用。'
    }
    return @{ AllowNoOriginalBackup = $allow }
}

if ($MyInvocation.InvocationName -ne '.') {
    $exitCode = 1
    try {
        $cliOptions = Resolve-AesCliOptions -Arguments $RemainingArguments -Command $Command
        if ($AllowNoOriginalBackup -and ([string]$Command).ToLowerInvariant() -notin @('install', 'elevated')) {
            throw '-AllowNoOriginalBackup 只能与 install 一起使用。'
        }
        $script:AesCliAllowNoOriginalBackup = [bool]$AllowNoOriginalBackup -or [bool]$cliOptions.AllowNoOriginalBackup
        Initialize-AesCliRuntime
        if ($Command -eq 'Elevated') {
            $exitCode = Invoke-AesReceiptWorker -Action $ElevatedAction -RunId $RunId -ReceiptId $ReceiptId -Mutation {
                Invoke-AesCliMutationCore -Action $ElevatedAction -FontPath $FontPath -AllowNoOriginalBackup:$script:AesCliAllowNoOriginalBackup
            }
        }
        else {
            if ($ReceiptId -or $RunId -or $ElevatedAction -or $FontPath) { throw '内部变更参数只能用于管理员子进程。' }
            $script:AesCliDataRoot = Get-AesCliDataRoot
            Initialize-AesCliDirectories
            $script:AesCliLogPath = Get-AesCliLogPath -Action $Command
            Write-AesCliLog -Message ('开始 CLI 操作：' + $Command)
            $exitCode = Invoke-AesCliCommand -RequestedCommand $Command -AllowNoOriginalBackup:$script:AesCliAllowNoOriginalBackup
        }
    }
    catch {
        try { Write-AesCliError $_.Exception.Message } catch { Write-Error $_.Exception.Message }
        $exitCode = 1
    }
    exit ([int]$exitCode)
}
