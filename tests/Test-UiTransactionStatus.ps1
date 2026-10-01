$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '..\lib\Bootstrap.ps1')
$tokens=$null; $errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\AppleEmojiSwitcher.ps1'),[ref]$tokens,[ref]$errors)
foreach($name in @('Get-AesStateValue','Get-AesStateSummary','Get-AesUiInstallPolicy','Get-AesCurrentFontLabel','Get-AesExternalDriftDetails','Get-AesMutationResultStatus','Get-AesStatus','Assert-AesElevatedOutcome')) {
    $node=$ast.Find({param($item) $item -is [Management.Automation.Language.FunctionDefinitionAst] -and $item.Name -eq $name},$true)
    if($null -eq $node){throw ('Missing production function: '+$name)}
    . ([scriptblock]::Create($node.Extent.Text))
}
$failed=Get-AesMutationResultStatus -State @{Status='Original'} -CoreResult @{Status='Failed';Reason='backup denied'}
if($failed.Status -ne 'failed' -or $failed.Message -ne 'backup denied'){throw 'A rolled-back failure was incorrectly presented as success.'}
$pending=Get-AesMutationResultStatus -State @{Status='PendingInstall'} -CoreResult @{Status='PendingInstall'}
if($pending.Status -ne 'pending_reboot' -or -not $pending.PendingReboot){throw 'Pending operation was not reported.'}
if((Get-AesCurrentFontLabel @{Status='Installed';InstallationMode='Pinned'}) -ne '苹果 Emoji（极简原版）'){throw 'GUI incorrectly described a CLI installation as supplemented.'}
if((Get-AesCurrentFontLabel @{Status='Installed';InstallationMode='Built'}) -ne '苹果 Emoji + 原生补齐'){throw 'GUI lost the full-font mode label.'}
if((Get-AesCurrentFontLabel @{Status='PendingInstall';InstallationMode='Pinned';CurrentHash=('a'*64);OriginalHash=('a'*64)}) -ne 'Segoe UI Emoji（Windows 原生）'){throw 'GUI claimed a queued font was already active.'}
if((Get-AesCurrentFontLabel @{Status='ExternalDrift'}) -ne '检测到外部字体改动'){throw 'GUI did not label an externally changed font.'}
$driftState=[ordered]@{
    Status='ExternalDrift'
    BackupExists=$true
    BackupValid=$true
    CurrentFont='C:\Windows\Fonts\seguiemj.ttf'
    CurrentHash=('a' * 64)
    OriginalHash=('b' * 64)
    RecordedOutputHash=('c' * 64)
    FontRegistryValue='seguiemj.ttf'
    FontOwner='TrustedInstaller'
    DiagnosticCode='FontBytesChanged'
    BackupPath='C:\ProgramData\AppleEmojiSwitcher\original\seguiemj.ttf'
    Reason='Current font bytes differ from both recorded identities.'
}
$summary=Get-AesStateSummary -State $driftState
foreach($field in @('CurrentFont','CurrentHash','OriginalHash','RecordedOutputHash','FontRegistryValue','FontOwner','DiagnosticCode','BackupPath')) {
    if(-not $summary.Contains($field)){throw ('GUI status summary omitted ExternalDrift field: '+$field)}
    if([string]$summary[$field] -ne [string]$driftState[$field]){throw ('GUI status summary changed ExternalDrift field: '+$field)}
}
$driftDetails=Get-AesExternalDriftDetails -State $driftState
foreach($expected in @('实际字体路径：','实际字体 SHA-256：','原始备份 SHA-256：','记录输出 SHA-256：','字体注册值：','字体所有者：','诊断码：FontBytesChanged','原因：','请勿删除或覆盖已有备份资料','Windows 更新','其他工具修改')) {
    if($driftDetails -notmatch [regex]::Escape($expected)){throw ('GUI ExternalDrift details omitted: '+$expected)}
}
if((Get-AesExternalDriftDetails -State @{Status='Installed'}) -ne ''){throw 'GUI displayed drift details for a normal Installed state.'}
if([string]::IsNullOrWhiteSpace((Get-AesExternalDriftDetails -State @{Status='ExternalDrift'}))){throw 'GUI failed to handle an ExternalDrift state with missing fields.'}
$start=[DateTime]::UtcNow
$script:childStatus=@{Timestamp=$start.AddSeconds(1).ToString('o');Action='Apply';Status='failed';Message='Actual queue verification error'}
$script:StatusPath=[IO.Path]::GetTempFileName()
try {
[IO.File]::WriteAllText($script:StatusPath,($script:childStatus | ConvertTo-Json))
$message=$null
try { Assert-AesElevatedOutcome -ExitCode 1 -ActionName 'Apply' -StartedUtc $start } catch { $message=$_.Exception.Message }
if($message -ne 'Actual queue verification error'){throw 'The elevated child error was replaced with a generic exit code.'}
$script:childStatus.Timestamp=$start.AddSeconds(-1).ToString('o')
[IO.File]::WriteAllText($script:StatusPath,($script:childStatus | ConvertTo-Json))
$message=$null
try { Assert-AesElevatedOutcome -ExitCode 1 -ActionName 'Apply' -StartedUtc $start } catch { $message=$_.Exception.Message }
if($message -eq 'Actual queue verification error' -or [string]::IsNullOrWhiteSpace($message)){throw 'A stale child status was accepted.'}
Assert-AesElevatedOutcome -ExitCode 0 -ActionName 'Apply' -StartedUtc $start
} finally { [IO.File]::Delete($script:StatusPath) }
'PASS UI transaction status: modes distinguished; rollback failure retained; pending reboot correctly reported; fresh child error preserved and stale error ignored.'

# Eligibility and backup trust are independent from transaction completion.
foreach ($status in @('NoTrustedOriginalBackup','BackupSkipped','ExternalDrift','BackupCorrupt','MissingOriginalBackup')) {
    $policy=Get-AesUiInstallPolicy @{Supported=$true;Status=$status;BackupExists=$true;BackupValid=$false}
    if(-not $policy.CanApply -or $policy.CanRestore -or -not $policy.UsePinnedApple -or -not $policy.NeedsConfirmation){throw ('No-backup GUI policy failed: '+$status)}
    if($policy.Warning -notmatch '跳过原始字体备份' -or $policy.Warning -notmatch '无法通过本程序恢复'){throw 'No-backup warning is incomplete.'}
}
foreach ($status in @('InterruptedTransaction','Unsupported','Error','NotApplied','PendingInstall','PendingRestore','Installed')) {
    if((Get-AesUiInstallPolicy @{Supported=$true;Status=$status}).CanApply){throw ('Unsafe/duplicate GUI apply enabled: '+$status)}
}
$nativePolicy=Get-AesUiInstallPolicy @{Supported=$true;Status='Original';BackupValid=$false}
if(-not $nativePolicy.CanApply -or $nativePolicy.UsePinnedApple -or -not $nativePolicy.NeedsConfirmation -or $nativePolicy.Warning -notmatch '先备份原生'){throw 'Native backup-first policy changed.'}
if((Get-AesUiInstallPolicy @{Supported=$true;Status='OriginalWithBackup';BackupValid=$true}).NeedsConfirmation){throw 'Valid original backup unnecessarily warned as unavailable.'}
if((Get-AesUiInstallPolicy @{Status='Installed';BackupExists=$true;BackupValid=$false}).CanRestore){throw 'Corrupt backup enabled restore.'}
if(-not (Get-AesUiInstallPolicy @{Status='Installed';BackupValid=$true}).CanRestore){throw 'Valid backup disabled restore.'}
if((Get-AesCurrentFontLabel @{Status='PendingInstall';BackupStatus='BackupSkipped'}) -match 'Windows 原生'){throw 'Unknown pending font was mislabeled native.'}
foreach($status in @('NoTrustedOriginalBackup','BackupSkipped','MissingOriginalBackup','ConfirmationRequired')) {
    if((Get-AesMutationResultStatus -State @{Status=$status} -CoreResult @{Status=$status;Reason='Consent required'}).Status -ne 'failed'){throw ('Unperformed mutation reported complete: '+$status)}
}
$skipSummary=Get-AesStateSummary @{Status='Installed';BackupValid=$false;BackupStatus='BackupSkipped';BackupReason='untrusted'}
if($skipSummary.BackupValid -or $skipSummary.BackupStatus -ne 'BackupSkipped' -or $skipSummary.BackupReason -ne 'untrusted'){throw 'Backup skip evidence missing from GUI status.'}
'PASS UI backup policy: no-backup confirmation, native-first, restore trust, pending labels and status evidence.'

$driftPolicy=Get-AesUiInstallPolicy @{Supported=$true;Status='ExternalDrift';BackupValid=$true}
if(-not $driftPolicy.CanApply -or -not $driftPolicy.NeedsConfirmation -or -not $driftPolicy.UsePinnedApple){throw 'External drift with trusted backup must confirm pinned replacement.'}
