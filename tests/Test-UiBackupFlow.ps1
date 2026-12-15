$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

. (Join-Path $PSScriptRoot '..\AppleEmojiSwitcher.ps1')

$fixtureName = 'AES-UiBackup-' + [guid]::NewGuid().ToString('N')
$fixture = Join-Path ([IO.Path]::GetTempPath()) $fixtureName
[void][IO.Directory]::CreateDirectory($fixture)
try {
    $script:DataRoot = $fixture
    $script:PackageRoot = Split-Path -Parent $PSScriptRoot
    $script:CachePath = Join-Path $fixture 'cache'
    $font = Join-Path $fixture '候选 字体.ttf'
    $report = Join-Path $fixture 'coverage.json'
    [IO.File]::WriteAllText($font, 'mock approved asset')
    [IO.File]::WriteAllText($report, '{}')

    $Action = 'Apply'
    $AllowNoOriginalBackup = $true
    $script:resourceCalls = 0
    $script:buildCalls = 0
    $script:elevated = $null
    $script:admin = $false
    function Test-AesAdministrator { return $script:admin }
    function Import-AesTransaction {}
    function Get-AesSystemState { return $script:state }
    function Initialize-AesFontResource { $script:resourceCalls++; return @{ AppleFont = $font } }
    function Initialize-AesResources { $script:resourceCalls++; return @{} }
    function Invoke-AesBuilder { $script:buildCalls++; return @{ FontPath = $font; CoveragePath = $report } }
    function Invoke-AesElevationReceipt {
        param($ScriptPath, $Arguments, $Action, $RunId)
        $script:elevated = @{ ScriptPath = $ScriptPath; Arguments = $Arguments; RunId = $RunId; Action = $Action }
        return (ConvertFrom-Json '{"ExitCode":0,"Status":"pending_reboot","Message":"替换已安排。","State":{"Status":"PendingInstall","InstallationMode":"Pinned"},"PendingReboot":true}')
    }

    $RunId = [guid]::NewGuid().ToString('N')
    $script:state = @{ Supported = $true; Status = 'NoTrustedOriginalBackup'; InstallationMode = 'Unknown'; BackupValid = $false; Reason = 'untrusted' }
    $exitCode = Invoke-AesWorkerAction
    $argsSent = $script:elevated.Arguments
    if ($exitCode -ne 0 -or $script:resourceCalls -ne 1 -or $script:buildCalls -ne 0 -or $argsSent -notcontains '-PinnedApple' -or $argsSent -notcontains '-AllowNoOriginalBackup' -or $argsSent -contains '-ReportPath') {
        throw '无备份替换必须携带同意并使用原版字体。'
    }
    if ($script:elevated.RunId -ne $RunId -or $script:elevated.Action -ne 'Apply' -or $script:elevated.ScriptPath -ne (Join-Path $script:PackageRoot 'AppleEmojiSwitcher.ps1')) { throw '提权没有绑定原引擎、本次请求和操作。' }
    if ($argsSent -contains '-UiRoot' -or $argsSent -contains '-CacheRoot' -or $argsSent -contains '-PackageRoot') { throw '管理员子进程收到了用户目录参数。' }
    $progress = Read-AesJson $script:RunPath
    if ($progress.Status -ne 'pending_reboot' -or $progress.State.Status -ne 'PendingInstall') { throw '发起进程未将管理员回执写入自己的进度文件。' }

    $RunId = [guid]::NewGuid().ToString('N')
    $AllowNoOriginalBackup = $false
    $script:resourceCalls = 0
    $script:elevated = $null
    $exitCode = Invoke-AesWorkerAction
    if ($exitCode -ne 1 -or $script:resourceCalls -ne 0 -or $null -ne $script:elevated -or (Read-AesJson $script:RunPath).Message -notmatch '请确认') {
        throw '缺少无备份同意时仍开始准备资源或提权。'
    }

    $RunId = [guid]::NewGuid().ToString('N')
    $AllowNoOriginalBackup = $true
    $script:state = @{ Supported = $true; Status = 'Original'; InstallationMode = 'Original'; BackupValid = $false; OriginalFont = $font; Reason = '' }
    $null = Invoke-AesWorkerAction
    $argsSent = $script:elevated.Arguments
    if ($script:buildCalls -ne 1 -or $argsSent -contains '-PinnedApple' -or $argsSent -notcontains '-AllowNoOriginalBackup' -or $argsSent -notcontains $report) {
        throw '原生字体未走构建路径，或提权时丢失覆盖报告和授权。'
    }

    foreach ($status in @('InterruptedTransaction', 'Finalizing', 'Cancelling', 'VerificationFailed')) {
        $RunId = [guid]::NewGuid().ToString('N')
        $script:state.Status = $status
        $script:resourceCalls = 0
        $script:elevated = $null
        $exitCode = Invoke-AesWorkerAction
        if ($exitCode -ne 1 -or $script:resourceCalls -or $null -ne $script:elevated) { throw "无资格状态仍开始处理资源：$status" }
    }

    $RunId = [guid]::NewGuid().ToString('N')
    $script:state.Status = 'Installed'
    $exitCode = Invoke-AesWorkerAction
    if ($exitCode -ne 0 -or $script:resourceCalls -or (Read-AesJson $script:RunPath).Status -ne 'installed') { throw '已有安装触发重复替换。' }

    $script:admin = $true
    function Install-AesFont {
        param($FontPath, $ReportPath, [switch]$PinnedApple, [switch]$AllowNoOriginalBackup)
        $script:installArguments = $PSBoundParameters
        return @{ Status = 'PendingInstall' }
    }
    $script:state = @{ Status = 'PendingInstall'; BackupValid = $false; BackupStatus = 'BackupSkipped' }
    $outcome = Invoke-AesMutationCore -ActionName Apply -FontPath $font -UsePinnedApple -BackupConsent
    if (-not $script:installArguments.PinnedApple -or -not $script:installArguments.AllowNoOriginalBackup -or $script:installArguments.ContainsKey('ReportPath') -or $outcome.Message -notmatch '无法通过本程序恢复') {
        throw '管理员事务未获得正确参数，或遗漏无备份提示。'
    }
    function Undo-AesPendingOperation { return @{ Status = 'Cancelled' } }
    $script:state = @{ Status = 'NoTrustedOriginalBackup'; BackupValid = $false }
    $outcome = Invoke-AesMutationCore -ActionName Cancel
    if ($outcome.Status -ne 'cancelled' -or $outcome.PendingReboot) { throw '无备份状态下完成取消后误报失败。' }

    function Undo-AesPendingOperation { return @{ Status = 'Failed'; Reason = 'queue removal completed but ACL rollback failed' } }
    $script:state = @{ Status = 'Cancelling'; BackupValid = $true }
    $outcome = Invoke-AesMutationCore -ActionName Cancel
    if ($outcome.Status -ne 'failed' -or $outcome.Message -notmatch '重试取消' -or $outcome.Detail -notmatch 'rollback failed') { throw '取消重试状态未保留失败原因。' }

    'PASS UI backup flow: eligibility, fixed font, native build, consent, scoped receipts and retryable cancellation.'
}
finally {
    $expected = [IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) $fixtureName))
    if ($fixture -eq $expected -and $fixtureName -match '^AES-UiBackup-[a-f0-9]{32}$') { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
