$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

. (Join-Path $PSScriptRoot '..\AppleEmojiSwitcher.ps1')

function Assert-AesEngine {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$fixtureName = 'AES-UiStatus-' + [guid]::NewGuid().ToString('N')
$fixture = Join-Path ([IO.Path]::GetTempPath()) $fixtureName
[void][IO.Directory]::CreateDirectory($fixture)
try {
    $script:PackageRoot = Join-Path $fixture 'package'
    $script:DataRoot = Join-Path $fixture 'ui'
    $script:CachePath = Join-Path $fixture 'cache'
    foreach ($child in @('bin', 'lib')) { [void][IO.Directory]::CreateDirectory((Join-Path $script:PackageRoot $child)) }
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\fonts.lock.json') -Destination $script:PackageRoot
    $renderer = Join-Path $script:PackageRoot 'bin\EmojiRender.exe'
    [IO.File]::WriteAllText($renderer, 'renderer fixture')
    $rendererHash = Get-AesSha256 $renderer

    $fontHash = '1' * 64
    $otherHash = '2' * 64
    $script:state = @{
        Supported = $true; Status = 'Installed'; InstallationMode = 'Built'; CurrentHash = $fontHash
        Build = 22631; VerificationPassed = $true; VerificationReason = 'verified fixture'; BackupValid = $true
        OperationId = 'fixture-operation'; DiagnosticCode = 'FixtureCode'; Reason = ''; ExtraScalar = 42; ExtraObject = @{}
    }
    $script:verificationCalls = 0
    $script:displayCalls = 0
    function Import-AesTransaction {}
    function Verify-AesInstallation { $script:verificationCalls++; return $script:state }
    function Get-AesCurrentState { throw '读取完整快照超过一次。' }

    $coverage = Join-Path $script:DataRoot 'build\matching\coverage.json'
    Write-AesJsonAtomic $coverage @{ status = 'passed_with_warnings'; outputSha256 = $fontHash }
    Write-AesJsonAtomic (Join-Path $script:DataRoot 'build\other\coverage.json') @{ status = 'passed'; outputSha256 = $otherHash }
    Write-AesJsonAtomic (Join-Path $script:DataRoot 'build\matching\renders\nested\coverage.json') @{ status = 'passed'; outputSha256 = $fontHash }
    Write-AesJsonAtomic (Join-Path $script:DataRoot 'build\failed\coverage.json') @{ status = 'failed'; outputSha256 = $fontHash }
    [IO.File]::SetLastWriteTimeUtc($coverage, [DateTime]::UtcNow.AddHours(-1))

    $displayRoot = Join-Path $script:CachePath 'display-verification'
    $script:matchingDisplay = Join-Path $displayRoot 'matching\display-verification.json'
    $display = @{ status = 'passed_with_warnings'; fontSha256 = $fontHash; rendererSha256 = $rendererHash; windowsBuild = '22631.5000' }
    Write-AesJsonAtomic $script:matchingDisplay $display
    [IO.File]::SetLastWriteTimeUtc($script:matchingDisplay, [DateTime]::UtcNow.AddHours(-1))
    foreach ($wrong in @(@{fontSha256 = $otherHash}, @{windowsBuild = '22631.5001'}, @{rendererSha256 = $otherHash})) {
        $stale = $display.Clone()
        foreach ($key in $wrong.Keys) { $stale[$key] = $wrong[$key] }
        Write-AesJsonAtomic (Join-Path $displayRoot ('stale-' + @($wrong.Keys)[0] + '\display-verification.json')) $stale
    }
    Write-AesJsonAtomic (Join-Path $displayRoot 'matching\diagnostics\nested\display-verification.json') $display
    [IO.File]::WriteAllText((Join-Path $script:PackageRoot 'lib\Verify-Display.ps1'), @'
function Get-AesDisplayWindowsBuild { return '22631.5000' }
function Invoke-AesDisplayVerification {
    param($PackageRoot, $State, $OutputRoot)
    $script:displayCalls++
    return @{ Status = 'passed_with_warnings'; Message = '表情显示核验通过，报告中有兼容性提示。'; ReportPath = $script:matchingDisplay }
}
'@, [Text.UTF8Encoding]::new($true))

    $inspection = Get-AesInspection
    Assert-AesEngine ($script:verificationCalls -eq 1 -and $inspection.VerificationPassed) 'Inspect 重复读取状态或遗漏文件权限核验。'
    Assert-AesEngine ($inspection.DisplayStatus -eq 'passed_with_warnings' -and $inspection.DisplayReport -eq $script:matchingDisplay) '显示报告没有匹配字体、完整 Windows 内部版本和渲染器。'
    Assert-AesEngine ($inspection.CoveragePath -eq $coverage -and $inspection.SourceVersion -match '^macos-') '覆盖报告与实际输出不符，或丢失资源版本。'
    Assert-AesEngine ($inspection.OperationId -eq 'fixture-operation' -and $inspection.ExtraScalar -eq 42 -and -not $inspection.Contains('ExtraObject')) 'Inspect 未保留原有标量字段。'
    Assert-AesEngine ($null -eq $inspection.LogPath -and -not [IO.Directory]::Exists((Join-Path $script:DataRoot 'logs'))) 'Inspect 创建了日志目录。'

    $display.status = 'failed'
    Write-AesJsonAtomic $script:matchingDisplay $display
    $inspection = Get-AesInspection
    Assert-AesEngine ($inspection.DisplayStatus -eq 'failed' -and $inspection.DisplayReport -eq $script:matchingDisplay) '匹配的失败显示报告未用于状态。'
    $script:state.VerificationPassed = $false
    $inspection = Get-AesInspection
    Assert-AesEngine ($inspection.DisplayStatus -eq 'none' -and $null -eq $inspection.DisplayReport) '文件权限失败时仍采用显示缓存。'
    $script:state.VerificationPassed = $true
    [IO.File]::Delete($script:matchingDisplay)
    Assert-AesEngine ((Get-AesInspection).DisplayStatus -eq 'none') '不匹配或嵌套的显示报告被采用。'
    $display.status = 'passed_with_warnings'
    Write-AesJsonAtomic $script:matchingDisplay $display

    $pending = @{ Supported = $true; Status = 'PendingInstall'; InstallationMode = 'Built'; PendingOutputHash = $otherHash; RecordedOutputHash = $fontHash }
    Assert-AesEngine ((Get-AesCoveragePath $pending) -eq (Join-Path $script:DataRoot 'build\other\coverage.json')) '待重启覆盖报告使用了旧安装哈希。'

    foreach ($status in @('NoTrustedOriginalBackup', 'BackupSkipped', 'ExternalDrift', 'BackupCorrupt', 'MissingOriginalBackup')) {
        $policy = Get-AesOperationPolicy @{ Supported = $true; Status = $status; BackupExists = $true; BackupValid = $false }
        Assert-AesEngine ($policy.CanApply -and $policy.UsePinnedApple -and $policy.NeedsConfirmation -and -not $policy.CanRestore -and $policy.Warning -match '无法通过本程序恢复') "无备份替换资格错误：$status"
    }
    $native = Get-AesOperationPolicy @{ Supported = $true; Status = 'Original'; BackupValid = $false }
    Assert-AesEngine ($native.CanApply -and -not $native.UsePinnedApple -and $native.NeedsConfirmation) '原生字体应先尝试创建备份。'
    $alreadyOriginal = Get-AesMutationPreflight 'Restore' @{ Supported = $true; Status = 'Original'; BackupValid = $false }
    Assert-AesEngine ($alreadyOriginal.Status -eq 'original') '原生字体无需备份即可确认已恢复。'
    $drift = Get-AesOperationPolicy @{ Supported = $true; Status = 'ExternalDrift'; BackupValid = $true }
    Assert-AesEngine ($drift.CanApply -and $drift.NeedsConfirmation -and $drift.Warning -match '保留已有') '外部改动状态未保留有备份的确认内容。'
    foreach ($status in @('Finalizing', 'VerificationFailed', 'InterruptedTransaction', 'Unsupported', 'Error')) {
        $policy = Get-AesOperationPolicy @{ Supported = $true; Status = $status; BackupValid = $true }
        Assert-AesEngine (-not ($policy.CanApply -or $policy.CanRestore -or $policy.CanCancel)) "允许对不合格状态发起操作：$status"
    }
    foreach ($status in @('PendingInstall', 'PendingRestore', 'Cancelling')) {
        $policy = Get-AesOperationPolicy @{ Supported = $true; Status = $status; BackupValid = $true }
        Assert-AesEngine (-not $policy.CanApply -and -not $policy.CanRestore -and $policy.CanCancel) "待重启或重试取消资格错误：$status"
    }

    $Action = 'Verify'
    $RunId = [guid]::NewGuid().ToString('N')
    $script:state.Status = 'VerificationFailed'
    $script:state.VerificationPassed = $false
    $script:verificationCalls = 0
    $null = Invoke-AesWorkerAction
    $failed = Read-AesJson $script:RunPath
    Assert-AesEngine ($script:verificationCalls -eq 1 -and $script:displayCalls -eq 0 -and $failed.Status -eq 'installed_unverified' -and -not $failed.ReportPath) '文件权限不通过时调用了显示核验。'

    $RunId = [guid]::NewGuid().ToString('N')
    $script:state.Status = 'Installed'
    $script:state.VerificationPassed = $true
    $script:verificationCalls = 0
    $null = Invoke-AesWorkerAction
    $verified = Read-AesJson $script:RunPath
    Assert-AesEngine ($script:verificationCalls -eq 1 -and $script:displayCalls -eq 1 -and $verified.ReportPath -eq $script:matchingDisplay -and $verified.Status -eq 'verified') 'Verify 重复读取了文件或丢失显示报告路径。'
    Assert-AesEngine ($verified.RunId -eq $RunId -and $verified.Percent -eq 100 -and [IO.File]::Exists($verified.LogPath)) '运行进度缺少编号、终态或日志。'
    Assert-AesEngine (-not [IO.File]::Exists((Join-Path $script:DataRoot 'status.json'))) '使用了旧全局状态文件。'
    $rejected = $false
    try { $null = Invoke-AesWorkerAction } catch [IO.IOException] { $rejected = $true }
    Assert-AesEngine ($rejected -and (Read-AesJson $script:RunPath).Status -eq 'verified') '重复运行编号覆盖了既有进度。'

    $Action = 'Apply'
    $RunId = [guid]::NewGuid().ToString('N')
    $script:RunPath = Join-Path $script:DataRoot ('runs\' + $RunId + '.json')
    $script:CurrentLogPath = Join-Path $script:DataRoot 'logs\progress.log'
    $script:RunPercent = 0
    $last = 0
    foreach ($event in @(@{ Stage = 'ready'; Percent = 100 }, @{ Stage = 'build'; Percent = 0 }, @{ Stage = 'build'; Percent = 95 }, @{ Stage = 'build'; Percent = 10 }, @{ Stage = 'build'; Percent = 100 })) {
        $event.Message = '正在处理字体。'
        Write-AesWorkerProgress $event
        $progress = Read-AesJson $script:RunPath
        Assert-AesEngine ($last -le $progress.Percent -and $progress.Percent -lt 85) '资源就绪或构建过程中出现进度回退。'
        $last = $progress.Percent
    }

    'PASS UI transaction status: shared eligibility, one verified snapshot, report identity, isolated runs and monotonic progress.'
}
finally {
    $expected = [IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) $fixtureName))
    if ($fixture -eq $expected -and $fixtureName -match '^AES-UiStatus-[a-f0-9]{32}$') { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
