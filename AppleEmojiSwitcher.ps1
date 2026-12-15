[CmdletBinding()]
param(
    [ValidateSet('Ui', 'Inspect', 'Apply', 'Restore', 'Cancel', 'Verify')]
    [string]$Action = 'Ui',
    [string]$RunId,
    [string]$PackageRoot,
    [string]$CacheRoot,
    [string]$UiRoot,
    [string]$PreparedFontPath,
    [string]$ReportPath,
    [string]$ReceiptId,
    [switch]$MutationOnly,
    [switch]$AllowNoOriginalBackup,
    [switch]$PinnedApple
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib\Common.ps1')

function Import-AesTransaction {
    $modulePath = Join-Path $script:PackageRoot 'lib\SystemTransaction.psm1'
    Import-Module -Name $modulePath -DisableNameChecking -ErrorAction Stop
}

function Get-AesCurrentState {
    Import-AesTransaction
    return (Get-AesSystemState)
}

function Get-AesStateSummary {
    param($State)
    if ($null -eq $State) { return $null }

    $summary = [ordered]@{}
    foreach ($name in @('Supported', 'Reason', 'WindowsVersion', 'Build', 'Architecture', 'IsElevated', 'Status', 'InstallationMode', 'CurrentFont', 'CurrentHash', 'OriginalFont', 'BackupExists', 'BackupValid', 'BackupStatus', 'BackupReason', 'BackupPath', 'OriginalHash', 'RecordedOutputHash', 'PendingOutputHash', 'FontRegistryValue', 'FontOwner', 'DiagnosticCode', 'Operation', 'OperationId', 'Message', 'SourceVersion', 'RenderVerificationPending', 'RestartRequired', 'VerificationPassed', 'VerificationReason')) {
        $summary[$name] = Get-AesProperty $State $name
    }
    $names = if ($State -is [Collections.IDictionary]) { $State.Keys } else { $State.PSObject.Properties.Name }
    foreach ($name in $names) {
        $value = Get-AesProperty $State $name
        if ($null -eq $value -or $value -is [string] -or $value -is [ValueType]) { $summary[$name] = $value }
    }
    return $summary
}

function Get-AesLatestReport {
    param([string]$Root, [string]$FileName, [scriptblock]$FilterReport)

    if (-not [IO.Directory]::Exists($Root)) { return $null }
    $files = foreach ($directory in [IO.Directory]::EnumerateDirectories($Root)) {
        $file = [IO.FileInfo]::new([IO.Path]::Combine($directory, $FileName))
        if ($file.Exists) { $file }
    }
    if ($null -eq $files) { return $null }
    Add-Type -AssemblyName System.Web.Extensions
    $serializer = [System.Web.Script.Serialization.JavaScriptSerializer]::new()
    $serializer.MaxJsonLength = [int]::MaxValue
    foreach ($file in ($files | Sort-Object LastWriteTimeUtc -Descending)) {
        try { $report = $serializer.DeserializeObject([IO.File]::ReadAllText($file.FullName, [Text.Encoding]::UTF8)) }
        catch [ArgumentException], [InvalidOperationException], [IO.IOException], [UnauthorizedAccessException] { continue }
        if ($report -is [Collections.IDictionary] -and (& $FilterReport $report)) { return @{ Path = $file.FullName; Report = $report } }
    }
    return $null
}

function Get-AesCoveragePath {
    param($State)
    if ($State.InstallationMode -ne 'Built') { return $null }
    $outputHash = switch ($State.Status) {
        'Installed' { $State.CurrentHash }
        'PendingInstall' { $State.PendingOutputHash }
    }
    if ($outputHash -notmatch '\A[0-9a-f]{64}\z') { return $null }
    $coverage = Get-AesLatestReport -Root (Join-Path $script:DataRoot 'build') -FileName 'coverage.json' -FilterReport {
        param($report)
        $report['outputSha256'] -eq $outputHash -and $report['status'] -in @('passed', 'passed_with_warnings')
    }
    if ($null -ne $coverage) { return $coverage.Path }
    return $null
}

function Get-AesDisplayReport {
    param($State)
    $renderer = Join-Path $script:PackageRoot 'bin\EmojiRender.exe'
    $root = Join-Path $script:CachePath 'display-verification'
    if (-not [IO.Directory]::Exists($root) -or -not [IO.File]::Exists($renderer)) { return $null }
    . (Join-Path $script:PackageRoot 'lib\Verify-Display.ps1')
    $windowsBuild = Get-AesDisplayWindowsBuild
    $rendererHash = Get-AesSha256 $renderer
    return (Get-AesLatestReport -Root $root -FileName 'display-verification.json' -FilterReport {
        param($report)
        $report['fontSha256'] -eq $State.CurrentHash -and $report['windowsBuild'] -eq $windowsBuild -and
            $report['rendererSha256'] -eq $rendererHash -and $report['status'] -in @('passed', 'passed_with_warnings', 'failed')
    })
}

function Get-AesInspection {
    Import-AesTransaction
    $state = Verify-AesInstallation
    $policy = Get-AesOperationPolicy $state
    $inspection = Get-AesStateSummary $state
    foreach ($field in @('CanApply', 'CanRestore', 'CanCancel', 'NeedsConfirmation', 'Warning', 'UsePinnedApple')) {
        $inspection[$field] = $policy[$field]
    }
    $inspection.VerificationPassed = [bool]$state.VerificationPassed
    $inspection.VerificationReason = [string]$state.VerificationReason
    $inspection.DisplayStatus = 'none'
    $inspection.DisplayReport = $null
    if ($state.Status -eq 'Installed' -and $state.InstallationMode -eq 'Built' -and $inspection.VerificationPassed) {
        $display = Get-AesDisplayReport $state
        if ($null -ne $display) {
            $inspection.DisplayStatus = ([string]$display.Report.status).ToLowerInvariant()
            $inspection.DisplayReport = $display.Path
        }
    }
    $inspection.CoveragePath = Get-AesCoveragePath $state
    $inspection.LogPath = Get-ChildItem -LiteralPath (Join-Path $script:DataRoot 'logs') -Filter '*.log' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1 -ExpandProperty FullName
    $lock = Get-AesPackageLock -PackageRoot $script:PackageRoot
    $inspection.SourceVersion = [string](Get-AesProperty $lock.font 'version')
    return $inspection
}

function Write-AesLog {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO',
        [string]$Path = $script:CurrentLogPath
    )
    $line = '[{0}] [{1}] {2}{3}' -f [DateTime]::UtcNow.ToString('o'), $Level, $Message, [Environment]::NewLine
    [IO.File]::AppendAllText($Path, $line, [Text.UTF8Encoding]::new($false))
}

function Write-AesStatus {
    param(
        [string]$Stage,
        [string]$Status,
        [string]$Message,
        [int]$Percent,
        [bool]$PendingReboot = $false,
        [string]$CoveragePath,
        [string]$ReportFile,
        $State
    )
    $script:RunPercent = [Math]::Max($script:RunPercent, [Math]::Min(100, $Percent))
    $payload = [ordered]@{
        RunId = $RunId
        Timestamp = [DateTime]::UtcNow.ToString('o')
        Action = $Action
        Stage = $Stage
        Status = $Status
        Message = $Message
        Percent = $script:RunPercent
        PendingReboot = $PendingReboot
        CoveragePath = $CoveragePath
        ReportPath = $ReportFile
        State = Get-AesStateSummary $State
        LogPath = $script:CurrentLogPath
    }
    Write-AesJsonAtomic -Path $script:RunPath -Value $payload -NewFile:($Stage -eq 'start')
}

function Start-AesCapturedProcess {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$WorkingDirectory,
        [scriptblock]$OutputLine,
        [scriptblock]$ErrorLine
    )

    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $FilePath
    $info.Arguments = (($Arguments | ForEach-Object { ConvertTo-AesCommandLineArgument -Value $_ }) -join ' ')
    $info.WorkingDirectory = $WorkingDirectory
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $info.StandardErrorEncoding = New-Object System.Text.UTF8Encoding($false)
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $info
    $outputLines = New-Object System.Collections.Generic.List[string]
    $stderrTask = $null
    try {
        if (-not $process.Start()) {
            throw ("无法启动进程：{0}" -f $FilePath)
        }
        # Keep stdout in this worker runspace so callbacks can safely update
        # status/log files under Windows PowerShell 5.1.  The event based
        # DataReceived API invokes a PowerShell scriptblock on a ThreadPool
        # thread, where no Runspace is available and PS5.1 throws.  Drain
        # stderr through a .NET task at the same time so a diagnostic burst
        # cannot fill the error pipe and deadlock the child.
        $stderrTask = $process.StandardError.ReadToEndAsync()
        while ($true) {
            $line = $process.StandardOutput.ReadLine()
            if ($null -eq $line) {
                break
            }
            [void]$outputLines.Add($line)
            if ($null -ne $OutputLine) {
                & $OutputLine $line | Out-Null
            }
        }
        $process.WaitForExit()
        $stderr = [string]$stderrTask.Result
        if (-not [string]::IsNullOrEmpty($stderr)) {
            foreach ($line in ($stderr -split "`r?`n")) {
                if ($line.Length -eq 0) {
                    continue
                }
                if ($null -ne $ErrorLine) {
                    & $ErrorLine $line | Out-Null
                }
            }
        }
        return [ordered]@{
            ExitCode = $process.ExitCode
            Stdout   = [string]::Join([Environment]::NewLine, $outputLines.ToArray())
            Stderr   = $stderr
        }
    }
    finally {
        $process.Dispose()
    }
}

function Invoke-AesBuilder {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Resources,
        [Parameter(Mandatory = $true)][string]$OriginalFont,
        [Parameter(Mandatory = $true)][string]$BuildRoot,
        [scriptblock]$Progress,
        [string]$LogPath
    )

    $builder = Join-Path $script:PackageRoot 'builder\build_font.py'
    $renderer = Join-Path $script:PackageRoot 'bin\EmojiRender.exe'
    if (-not (Test-Path -LiteralPath $builder -PathType Leaf)) {
        throw ("缺少字体构建器：{0}" -f $builder)
    }
    if (-not (Test-Path -LiteralPath $renderer -PathType Leaf)) {
        throw ("缺少表情渲染器：{0}" -f $renderer)
    }
    if (-not (Test-Path -LiteralPath $Resources.Python -PathType Leaf)) {
        throw ("Python 运行时不存在：{0}" -f $Resources.Python)
    }
    [IO.Directory]::CreateDirectory($BuildRoot) | Out-Null

    $arguments = @(
        '-I',
        '-B',
        '-X',
        'utf8',
        $builder,
        '--apple', [string]$Resources.AppleFont,
        '--windows', $OriginalFont,
        '--unicode-dir', [string]$Resources.UnicodeDir,
        '--renderer', $renderer,
        '--output', $BuildRoot
    )
    $coverage = Join-Path $BuildRoot 'coverage.json'
    $script:LastBuildCoveragePath = [IO.Path]::GetFullPath($coverage)
    Invoke-AesProgress -Progress $Progress -Stage 'build' -Percent 0 -Message '正在构建混合字体。'
    $outputLine = {
        param([string]$line)
        if ([string]::IsNullOrWhiteSpace($line)) {
            return
        }
        if (-not [string]::IsNullOrWhiteSpace($LogPath)) {
            Write-AesLog -Path $LogPath -Message ("builder stdout: {0}" -f $line)
        }
        if ($line.StartsWith('{')) {
            $event = ConvertFrom-Json -InputObject $line
            Invoke-AesProgress -Progress $Progress -Stage 'build' -Percent $event.percent -Message $event.message
        }
    }.GetNewClosure()
    $errorLine = {
        param([string]$line)
        if (-not [string]::IsNullOrWhiteSpace($LogPath) -and -not [string]::IsNullOrWhiteSpace($line)) {
            Write-AesLog -Path $LogPath -Message ("builder stderr: {0}" -f $line) -Level 'WARN'
        }
    }.GetNewClosure()
    # JSONL stdout is consumed line by line while the worker is still running;
    # stderr is drained independently so a diagnostic burst cannot deadlock
    # the child process.
    $result = Start-AesCapturedProcess -FilePath ([string]$Resources.Python) -Arguments $arguments -WorkingDirectory $script:PackageRoot -OutputLine $outputLine -ErrorLine $errorLine
    if ([int]$result.ExitCode -ne 0) {
        # The builder writes a failed coverage report before returning a
        # nonzero exit code. Preserve its actual error for the UI; localized
        # display differences are warnings in the current builder policy.
        $failureMessage = $null
        if (Test-Path -LiteralPath $coverage -PathType Leaf) {
            try {
                $encoding = New-Object System.Text.UTF8Encoding($false)
                $failedReport = [IO.File]::ReadAllText($coverage, $encoding) | ConvertFrom-Json
                $errorValue = Get-AesProperty -InputObject $failedReport -Name 'errors'
                $reportErrors = @()
                if ($null -ne $errorValue) {
                    $reportErrors = @($errorValue)
                }
                if ($reportErrors.Count -gt 0) {
                    $failureMessage = [string]$reportErrors[$reportErrors.Count - 1]
                }
            }
            catch {
                # A malformed or incomplete diagnostic report should retain
                # the generic process failure while the report remains visible.
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($failureMessage)) {
            throw $failureMessage
        }
        throw ("字体构建器失败，退出码 {0}。" -f $result.ExitCode)
    }

    $hybrid = Join-Path $BuildRoot 'hybrid.ttf'
    if (-not (Test-Path -LiteralPath $hybrid -PathType Leaf)) {
        throw '字体构建器未生成 hybrid.ttf，已停止系统变更。'
    }
    if (-not (Test-Path -LiteralPath $coverage -PathType Leaf)) {
        throw '字体构建器未生成 coverage.json，已停止系统变更。'
    }
    Invoke-AesProgress -Progress $Progress -Stage 'build' -Percent 100 -Message '混合字体与覆盖率报告已生成。'
    return [ordered]@{ FontPath = [IO.Path]::GetFullPath($hybrid); CoveragePath = [IO.Path]::GetFullPath($coverage); BuildRoot = [IO.Path]::GetFullPath($BuildRoot) }
}

function Write-AesWorkerProgress {
    param($Event)
    $percent = switch ($Event.Stage) {
        'build' { 62 + [int][Math]::Floor(0.22 * $Event.Percent) }
        'cache' { 12 }
        'download' { [int][Math]::Floor(0.12 * $Event.Percent) }
        default { [Math]::Min(60, [int]$Event.Percent) }
    }
    Write-AesStatus -Stage $Event.Stage -Status 'running' -Percent $percent -Message $Event.Message
    Write-AesLog -Message $Event.Message
}

function New-AesWorkerOutcome {
    param([string]$Status, [string]$Message, $State, [string]$Detail, [string]$ReportPath)
    return @{
        Status = $Status
        Message = $Message
        State = $State
        Detail = $Detail
        ReportPath = $ReportPath
        PendingReboot = ($Status -eq 'pending_reboot')
        ExitCode = [int]($Status -eq 'failed')
    }
}

function Get-AesMutationPreflight {
    param([string]$ActionName, $State)
    $policy = Get-AesOperationPolicy $State
    if (-not $State.Supported) { return (New-AesWorkerOutcome 'failed' '无法在当前系统执行字体操作，请查看日志。' $State $State.Reason) }
    if ($policy.Finalizing) { return (New-AesWorkerOutcome 'failed' '上次字体操作正在收尾，请稍后重试。' $State) }
    if ($policy.RetryCancel -and $ActionName -ne 'Cancel') { return (New-AesWorkerOutcome 'failed' '上次取消尚未完成，请先重试取消。' $State) }
    if ($policy.Pending -and $ActionName -ne 'Cancel') { return (New-AesWorkerOutcome 'pending_reboot' '已有字体操作等待重启。' $State) }

    switch ($ActionName) {
        'Apply' {
            if ($State.Status -eq 'Installed') {
                $message = '苹果 Emoji 字体已经安装。'
                if (-not $State.BackupValid) { $message += ' ' + $policy.Warning }
                return (New-AesWorkerOutcome 'installed' $message $State)
            }
            if (-not $policy.CanApply) { return (New-AesWorkerOutcome 'failed' '当前字体状态无法安排替换，请查看日志。' $State $State.Reason) }
            if ($policy.UsePinnedApple -and -not $State.BackupValid -and -not $AllowNoOriginalBackup) {
                return (New-AesWorkerOutcome 'failed' ($policy.Warning + ' 请确认后重试。') $State)
            }
        }
        'Restore' {
            if ($State.Status -in @('Original', 'OriginalWithBackup')) { return (New-AesWorkerOutcome 'original' '当前使用 Windows 原生 Emoji 字体。' $State) }
            if (-not $State.BackupValid) { return (New-AesWorkerOutcome 'failed' $policy.Warning $State) }
            if (-not $policy.CanRestore) { return (New-AesWorkerOutcome 'failed' '当前字体状态无法安排恢复，请查看日志。' $State $State.Reason) }
        }
    }
    return $null
}

function Get-AesMutationResultStatus {
    param([string]$ActionName, $Result, $State)
    if ($Result.Status -eq 'Finalizing') { return (New-AesWorkerOutcome 'failed' '上次字体操作正在收尾，请稍后重试。' $State $Result.Reason) }
    if ($Result.Status -eq 'Cancelling' -or $State.Status -eq 'Cancelling') {
        return (New-AesWorkerOutcome 'failed' '取消尚未完成，请重试取消。' $State $Result.Reason)
    }
    if ($ActionName -eq 'Cancel' -and $Result.Status -in @('Cancelled', 'NoPendingOperation')) {
        $message = if ($Result.Status -eq 'Cancelled') { '已取消待重启的字体操作。' } else { '当前没有可取消的字体操作。' }
        return (New-AesWorkerOutcome 'cancelled' $message $State)
    }
    if ($Result.Status -eq 'ConfirmationRequired') {
        return (New-AesWorkerOutcome 'failed' '无法创建有效的原始字体备份。请确认无备份时仍要替换后重试。' $State $Result.Reason)
    }
    if ($ActionName -eq 'Apply' -and $Result.Status -in @('PendingInstall', 'Installed')) {
        $message = if ($Result.Status -eq 'Installed') { '苹果 Emoji 字体已经安装。' } else { '替换已安排。保存工作后重启电脑即可生效。' }
        if (-not $State.BackupValid) { $message += ' 没有有效的原始备份，无法通过本程序恢复 Windows 原生字体。' }
        $status = if ($Result.Status -eq 'Installed') { 'installed' } else { 'pending_reboot' }
        return (New-AesWorkerOutcome $status $message $State)
    }
    if ($ActionName -eq 'Restore' -and $Result.Status -eq 'PendingRestore') {
        return (New-AesWorkerOutcome 'pending_reboot' '恢复已安排。保存工作后重启电脑即可生效。' $State)
    }
    if ($ActionName -eq 'Restore' -and $Result.Status -in @('Original', 'OriginalWithBackup')) {
        return (New-AesWorkerOutcome 'original' '当前使用 Windows 原生 Emoji 字体。' $State)
    }
    if ($Result.Status -in @('PendingInstall', 'PendingRestore')) {
        return (New-AesWorkerOutcome 'pending_reboot' '已有字体操作等待重启。' $State)
    }
    return (New-AesWorkerOutcome 'failed' '字体操作未能完成，请查看日志中的原因。' $State $Result.Reason)
}

function Invoke-AesMutationCore {
    param(
        [string]$ActionName,
        [string]$FontPath,
        [string]$ReportFile,
        [switch]$UsePinnedApple,
        [switch]$BackupConsent
    )
    if (-not (Test-AesAdministrator)) { throw '系统变更必须在管理员进程中执行。' }
    Import-AesTransaction
    $result = switch ($ActionName) {
        'Apply' {
            $install = @{ FontPath = $FontPath; AllowNoOriginalBackup = [bool]$BackupConsent }
            if ($UsePinnedApple) { $install.PinnedApple = $true }
            else { $install.ReportPath = $ReportFile }
            Install-AesFont @install
        }
        'Restore' { Restore-AesFont }
        'Cancel' { Undo-AesPendingOperation }
    }
    $state = Get-AesSystemState
    return (Get-AesMutationResultStatus $ActionName $result $state)
}

function Start-AesElevatedMutation {
    param(
        [string]$ActionName,
        [string]$FontPath,
        [string]$ReportFile,
        [switch]$UsePinnedApple,
        [switch]$BackupConsent
    )
    $arguments = @('-Action', $ActionName, '-MutationOnly')
    if ($ActionName -eq 'Apply') {
        $arguments += @('-PreparedFontPath', $FontPath)
        if ($UsePinnedApple) { $arguments += '-PinnedApple' }
        else { $arguments += @('-ReportPath', $ReportFile) }
        if ($BackupConsent) { $arguments += '-AllowNoOriginalBackup' }
    }
    return (Invoke-AesElevationReceipt -ScriptPath $PSCommandPath -Arguments $arguments -Action $ActionName -RunId $RunId)
}

function Invoke-AesVerify {
    param($verified)
    $policy = Get-AesOperationPolicy $verified
    if ($policy.Finalizing) { return (New-AesWorkerOutcome 'awaiting_verification' '上次字体操作正在收尾，完成后即可核验。' $verified) }
    if ($policy.RetryCancel) { return (New-AesWorkerOutcome 'awaiting_verification' '上次取消尚未完成，请先重试取消。' $verified) }
    if ($policy.Pending) { return (New-AesWorkerOutcome 'pending_reboot' '当前有待重启操作，重启后可以核验字体。' $verified) }
    if ($verified.Status -notin @('Installed', 'Original', 'OriginalWithBackup', 'VerificationFailed')) {
        return (New-AesWorkerOutcome 'awaiting_verification' '当前字体状态无法确认，请查看日志。' $verified $verified.VerificationReason)
    }
    if (-not $verified.VerificationPassed) {
        return (New-AesWorkerOutcome 'installed_unverified' '字体文件或权限核验未通过，请查看日志中的原因。' $verified $verified.VerificationReason)
    }
    if ($verified.Status -in @('Original', 'OriginalWithBackup')) {
        return (New-AesWorkerOutcome 'original' 'Windows 原生 Emoji 字体的文件与权限核验通过。' $verified)
    }
    if ($verified.InstallationMode -eq 'Pinned') {
        $message = '苹果原版字体的文件与权限核验通过。'
        if (-not $verified.BackupValid) { $message += ' 没有有效的原始备份，无法通过本程序恢复 Windows 原生字体。' }
        return (New-AesWorkerOutcome 'installed' $message $verified)
    }
    if ($verified.InstallationMode -ne 'Built') {
        return (New-AesWorkerOutcome 'awaiting_verification' '字体文件与权限核验通过，安装模式无法确认。' $verified)
    }

    Write-AesStatus -Stage 'display_verify' -Status 'running' -Percent 50 -Message '正在核验表情的实际显示效果。' -State $verified
    . (Join-Path $script:PackageRoot 'lib\Verify-Display.ps1')
    $display = Invoke-AesDisplayVerification -PackageRoot $script:PackageRoot -State $verified -OutputRoot (Join-Path $script:CachePath 'display-verification')
    if ($display.Status -in @('passed', 'passed_with_warnings')) {
        return (New-AesWorkerOutcome 'verified' $display.Message $verified -ReportPath $display.ReportPath)
    }
    return (New-AesWorkerOutcome 'installed_unverified' '字体文件与权限核验通过，表情显示核验未通过。' $verified $display.Message -ReportPath $display.ReportPath)
}

function Invoke-AesWorkerAction {
    $script:RunPath = Join-Path $script:DataRoot ('runs\' + $RunId + '.json')
    $script:RunPercent = 0
    $script:LastBuildCoveragePath = $null
    $script:CurrentLogPath = Join-Path $script:DataRoot ('logs\{0}-{1}-{2}.log' -f [DateTime]::Now.ToString('yyyyMMdd-HHmmss-fff'), $Action.ToLowerInvariant(), $RunId)
    Write-AesStatus -Stage 'start' -Status 'running' -Percent 0 -Message '正在读取系统状态。'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $script:CurrentLogPath))
    Write-AesLog -Message ('开始操作：' + $Action)

    $state = $null
    try {
        if ($Action -eq 'Verify') {
            Import-AesTransaction
            $state = Verify-AesInstallation
            $outcome = Invoke-AesVerify $state
        }
        else {
            $state = Get-AesCurrentState
            $outcome = Get-AesMutationPreflight $Action $state
            if ($null -eq $outcome) {
                $mutation = @{ ActionName = $Action }
                if ($Action -eq 'Apply') {
                    $policy = Get-AesOperationPolicy $state
                    $progress = { param($event) Write-AesWorkerProgress $event }
                    if ($policy.UsePinnedApple) {
                        $resources = Initialize-AesFontResource -PackageRoot $script:PackageRoot -CacheRoot $script:CachePath -Progress $progress
                        $mutation.FontPath = $resources.AppleFont
                    }
                    else {
                        $resources = Initialize-AesResources -PackageRoot $script:PackageRoot -CacheRoot $script:CachePath -Progress $progress
                        $build = Invoke-AesBuilder -Resources $resources -OriginalFont $state.OriginalFont -BuildRoot (Join-Path $script:DataRoot ('build\' + $RunId)) -Progress $progress -LogPath $script:CurrentLogPath
                        $mutation.FontPath = $build.FontPath
                        $mutation.ReportFile = $build.CoveragePath
                    }
                    $mutation.UsePinnedApple = $policy.UsePinnedApple
                    $mutation.BackupConsent = [bool]$AllowNoOriginalBackup
                }
                if (Test-AesAdministrator) {
                    $outcome = Invoke-AesMutationCore @mutation
                }
                else {
                    $percent = if ($Action -eq 'Apply') { 85 } else { 10 }
                    Write-AesStatus -Stage 'elevation' -Status 'waiting_for_elevation' -Percent $percent -Message '等待系统变更所需的管理员授权。' -State $state
                    $outcome = Start-AesElevatedMutation @mutation
                }
            }
        }
    }
    catch [OperationCanceledException] {
        $outcome = New-AesWorkerOutcome 'cancelled' '本次字体操作已取消。' $state $_.Exception.Message
    }
    catch {
        $outcome = New-AesWorkerOutcome 'failed' '字体操作未能完成，请查看日志中的原因。' $state $_.Exception.Message
    }

    $finalState = $outcome.State
    if ($null -eq $finalState) { $finalState = $state }
    $coverage = if ($null -ne $finalState) { Get-AesCoveragePath $finalState }
    $report = [string](Get-AesProperty $outcome 'ReportPath')
    if (-not $report -and $Action -ne 'Verify') {
        $report = $coverage
        if (-not $report -and $script:LastBuildCoveragePath -and [IO.File]::Exists($script:LastBuildCoveragePath)) { $report = $script:LastBuildCoveragePath }
    }
    $stage = if ($Action -eq 'Verify') { 'verify' } else { 'mutation' }
    $detail = [string](Get-AesProperty $outcome 'Detail')
    if ($detail) { Write-AesLog -Message $detail -Level WARN }
    Write-AesLog -Message $outcome.Message
    Write-AesStatus -Stage $stage -Status $outcome.Status -Percent 100 -Message $outcome.Message -PendingReboot $outcome.PendingReboot -State $finalState -CoveragePath $coverage -ReportFile $report
    return [int]$outcome.ExitCode
}

if ($MyInvocation.InvocationName -eq '.') { return }

if ($Action -eq 'Ui') {
    $exe = Join-Path $PSScriptRoot 'AppleEmojiSwitcher.exe'
    if (-not [IO.File]::Exists($exe)) { throw '找不到 AppleEmojiSwitcher.exe，请使用完整的桌面应用包。' }
    Start-Process -FilePath $exe -WorkingDirectory $PSScriptRoot
    return
}

Initialize-AesPowerShellModules
$script:PackageRoot = $PSScriptRoot
if ($MutationOnly) {
    if ($Action -notin @('Apply', 'Restore', 'Cancel') -or $PackageRoot -or $CacheRoot -or $UiRoot) {
        throw '管理员进程只接受系统变更与回执参数。'
    }
    exit (Invoke-AesReceiptWorker -Action $Action -RunId $RunId -ReceiptId $ReceiptId -Mutation {
        Invoke-AesMutationCore -ActionName $Action -FontPath $PreparedFontPath -ReportFile $ReportPath -UsePinnedApple:$PinnedApple -BackupConsent:$AllowNoOriginalBackup
    })
}

if ($ReceiptId -or $PreparedFontPath -or $ReportPath -or $PinnedApple) { throw '内部变更参数只能用于管理员子进程。' }
if ($PackageRoot) { $script:PackageRoot = [IO.Path]::GetFullPath($PackageRoot) }
$appData = Join-Path (Get-AesLocalAppDataRoot) 'AppleEmojiSwitcher'
$script:DataRoot = if ($UiRoot) { [IO.Path]::GetFullPath($UiRoot) } else { Join-Path $appData 'ui' }
$script:CachePath = if ($CacheRoot) { [IO.Path]::GetFullPath($CacheRoot) } else { Join-Path $appData 'cache' }
if ($Action -eq 'Inspect') {
    $json = ConvertTo-Json -InputObject (Get-AesInspection) -Compress -Depth 4
    $bytes = [Text.Encoding]::UTF8.GetBytes($json + [Environment]::NewLine)
    $stdout = [Console]::OpenStandardOutput()
    $stdout.Write($bytes, 0, $bytes.Length)
    $stdout.Flush()
    return
}

if (-not (Test-AesRunId $RunId)) { throw '每次后台操作需要 32 位 GUID 格式的运行编号。' }
$RunId = $RunId.ToLowerInvariant()
if ($Action -eq 'Apply') { . (Join-Path $PSScriptRoot 'lib\Bootstrap.ps1') }
exit (Invoke-AesWorkerAction)
