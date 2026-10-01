$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
. (Join-Path $PSScriptRoot '..\lib\Bootstrap.ps1')
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\AppleEmojiSwitcher.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors[0] }
foreach ($name in @('Get-AesStateValue','Get-AesUiInstallPolicy','Invoke-AesWorkerAction','Invoke-AesMutationCore','Get-AesMutationResultStatus')) {
    $node = $ast.Find({ param($item) $item -is [Management.Automation.Language.FunctionDefinitionAst] -and $item.Name -eq $name }, $true)
    . ([scriptblock]::Create($node.Extent.Text))
}

# Execute the real GUI worker and mutation dispatch with isolated IO boundaries.
# No downloads, elevation, system font writes, queue writes or WPF dialogs occur.
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('AES-UiBackup-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixture)
try {
    $script:DataRoot = $fixture
    $script:PackageRoot = Split-Path -Parent $PSScriptRoot
    $script:AppRoot = $script:PackageRoot
    $script:ScriptPath = Join-Path $script:PackageRoot 'AppleEmojiSwitcher.ps1'
    $font = Join-Path $fixture 'approved.ttf'
    $report = Join-Path $fixture 'coverage.json'
    [IO.File]::WriteAllText($font, 'mock approved asset')
    [IO.File]::WriteAllText($report, '{}')
    $CacheRoot = $fixture; $ReportPath = ''; $CoveragePath = ''; $PreparedFontPath = ''
    $MutationOnly = $false; $PinnedApple = $false; $AllowNoOriginalBackup = $true
    $script:LastBuildCoveragePath = $null
    $script:resourceCalls = 0; $script:buildCalls = 0; $script:elevated = $null
    function Initialize-AesAppDirectories {}
    function Get-AesLogPath { return (Join-Path $fixture 'test.log') }
    function Write-AesLog {}
    function Write-AesStatus { param($Message, $State, $Status) $script:lastMessage = $Message; $script:lastStatus = $Status }
    function Get-AesCurrentState { return $script:state }
    function Test-AesSupported {}
    function Invoke-AesWorkerProgress { return {} }
    function Test-AesAdministrator { return $script:admin }
    function Initialize-AesFontResource { $script:resourceCalls++; return @{ AppleFont = $font; CacheRoot = $fixture } }
    function Initialize-AesResources { $script:resourceCalls++; return @{ CacheRoot = $fixture } }
    function Get-AesOriginalFontPath { return $font }
    function Invoke-AesBuilder { $script:buildCalls++; return @{ FontPath = $font; CoveragePath = $report } }
    function Start-AesElevatedMutation {
        param($ActionName,$FontPath,$ReportFile,$CachePath,$CoverageFile,[switch]$UsePinnedApple,[switch]$BackupConsent)
        $script:elevated = @{ Pinned = [bool]$UsePinnedApple; Consent = [bool]$BackupConsent; Font = $FontPath; Report = $ReportFile }
        return 0
    }
    function Assert-AesElevatedOutcome { param($ExitCode) if ($ExitCode -ne 0) { throw 'Unexpected worker failure' } }
    $script:admin = $false
    $script:state = @{ Supported = $true; Status = 'NoTrustedOriginalBackup'; BackupValid = $false; Reason = 'untrusted' }
    Invoke-AesWorkerAction -ActionName Apply
    if ($script:resourceCalls -ne 1 -or $script:buildCalls -ne 0 -or -not $script:elevated.Pinned -or -not $script:elevated.Consent -or $script:elevated.Report) { throw 'Skipped-backup GUI path must install pinned bytes with consent and no native builder.' }

    $AllowNoOriginalBackup = $false; $script:resourceCalls = 0; $script:elevated = $null
    $refused = $false
    try { Invoke-AesWorkerAction -ActionName Apply } catch { $refused = $true }
    if (-not $refused -or $script:resourceCalls -ne 0 -or $null -ne $script:elevated) { throw 'Missing consent must stop before downloading or elevating.' }

    $AllowNoOriginalBackup = $true
    $script:state = @{ Supported = $true; Status = 'Original'; BackupValid = $false }
    Invoke-AesWorkerAction -ActionName Apply
    if ($script:buildCalls -ne 1 -or $script:elevated.Pinned -or -not $script:elevated.Consent -or $script:elevated.Report -ne $report) { throw 'Native GUI path must retain verified building and pass fallback consent.' }

    $script:state = @{ Supported = $true; Status = 'InterruptedTransaction'; Reason = 'corrupt journal' }
    $script:resourceCalls = 0; $script:elevated = $null; $refused = $false
    try { Invoke-AesWorkerAction -ActionName Apply } catch { $refused = $true }
    if (-not $refused -or $script:resourceCalls -or $script:elevated) { throw 'Broken transaction must remain blocked before resource work.' }

    # Already-elevated and UAC child workers both use this exact dispatch.
    $script:admin = $true
    function Import-AesTransaction {}
    function Invoke-AesCore {
        param($Name, $Arguments)
        if ($Name -ne 'Install-AesFont') { throw 'Unexpected mutation' }
        $script:installArguments = $Arguments
        return @{ Status = 'PendingInstall' }
    }
    $script:state = @{ Status = 'PendingInstall'; BackupValid = $false; BackupStatus = 'BackupSkipped' }
    $null = Invoke-AesMutationCore -ActionName Apply -FontPath $font -ReportFile $report -UsePinnedApple -BackupConsent
    if (-not $script:installArguments.PinnedApple -or -not $script:installArguments.AllowNoOriginalBackup -or $script:installArguments.ContainsKey('ReportPath')) { throw 'Elevated GUI dispatch lost pinned mode or explicit consent.' }
    if ($script:lastMessage -notmatch '无法通过本程序恢复') { throw 'Completed skipped-backup transaction hid recovery limitation.' }

    function Invoke-AesCore { param($Name) if ($Name -eq 'Undo-AesPendingOperation') { return @{Status='Cancelled'} }; throw 'Unexpected cancellation call' }
    $script:state = @{ Status = 'NoTrustedOriginalBackup'; BackupValid = $false }
    $cancelResult = Invoke-AesMutationCore -ActionName Cancel
    if ($cancelResult.Status -ne 'cancelled') { throw 'Successful no-backup cancellation was reported as failed.' }

    function Invoke-AesCore { param($Name) if ($Name -eq 'Confirm-AesState') { return $script:state }; throw 'Unexpected verification call' }
    $script:state = @{ Status = 'NoTrustedOriginalBackup'; BackupValid = $false }
    Invoke-AesWorkerAction -ActionName Verify
    if ($script:lastStatus -ne 'awaiting_verification') { throw 'NoTrustedOriginalBackup was falsely verified as installed/original.' }

    # Evaluate production argument construction, stopping at the process boundary.
    # Static Process.Start cannot be mocked by overriding Start-Process.
    $node = $ast.Find({ param($item) $item -is [Management.Automation.Language.FunctionDefinitionAst] -and $item.Name -eq 'Start-AesBackgroundAction' }, $true)
    $body = $node.Extent.Text.Replace('$process = [Diagnostics.Process]::Start($info)', 'return $info.Arguments')
    if ($body -eq $node.Extent.Text) { throw 'Background process boundary changed; refuse to execute.' }
    . ([scriptblock]::Create($body))
    $arguments = Start-AesBackgroundAction -ActionName Apply -CachePath $fixture -BackupConsent
    if ($arguments -notmatch '-AllowNoOriginalBackup') { throw 'GUI background child lost explicit consent.' }
    $arguments = Start-AesBackgroundAction -ActionName Apply -CachePath $fixture
    if ($arguments -match '-AllowNoOriginalBackup') { throw 'GUI background child fabricated consent.' }
    $node = $ast.Find({ param($item) $item -is [Management.Automation.Language.FunctionDefinitionAst] -and $item.Name -eq 'Start-AesElevatedMutation' }, $true)
    $body = $node.Extent.Text.Replace('$process = $null', 'return $info.Arguments')
    if ($body -eq $node.Extent.Text) { throw 'UAC process boundary changed; refuse to execute.' }
    . ([scriptblock]::Create($body))
    $arguments = Start-AesElevatedMutation -ActionName Apply -FontPath $font -CachePath $fixture -UsePinnedApple -BackupConsent
    if ($arguments -notmatch '-PinnedApple' -or $arguments -notmatch '-AllowNoOriginalBackup') { throw 'GUI UAC child lost explicit consent or pinned mode.' }

    # Exercise the actual click-handler worker, substituting only the modal response.
    $node = $ast.Find({ param($item) $item -is [Management.Automation.Language.FunctionDefinitionAst] -and $item.Name -eq 'Start-AesUiWorker' }, $true)
    . ([scriptblock]::Create($node.Extent.Text))
    function Test-AesUiBusy { return $false }
    function Confirm-AesUiReplacement { param($Owner,$Message) $script:prompt = $Message; return $script:acceptPrompt }
    function Start-AesBackgroundAction { param($ActionName,$CachePath,[switch]$BackupConsent) $script:started = $true; $script:passedConsent = [bool]$BackupConsent; return @{Mock=$true} }
    $window=$null
    $statusText=[pscustomobject]@{Text=''}; $progressText=[pscustomobject]@{Text=''}; $progressBar=[pscustomobject]@{Value=0}
    $script:state=@{Supported=$true;Status='NoTrustedOriginalBackup';BackupValid=$false}
    $script:acceptPrompt=$false; $script:started=$false
    Start-AesUiWorker -ActionName Apply
    if($script:started -or $statusText.Text -notmatch '已取消替换'){throw 'Declined GUI warning still launched a worker.'}
    $script:acceptPrompt=$true
    Start-AesUiWorker -ActionName Apply
    if(-not $script:started -or -not $script:passedConsent -or $script:prompt -notmatch '无法通过本程序恢复'){throw 'Accepted GUI warning did not pass explicit backup consent.'}
    $script:state=@{Supported=$true;Status='ExternalDrift';BackupValid=$true}; $script:started=$false
    Start-AesUiWorker -ActionName Apply
    if(-not $script:started -or $script:passedConsent -or $script:prompt -notmatch '保留已有'){throw 'Valid-backup drift confirmation fabricated no-backup consent.'}

} finally {
    $resolved = [IO.Path]::GetFullPath($fixture)
    $temporary = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if ($resolved.StartsWith($temporary, [StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($resolved) -like 'AES-UiBackup-*') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
'PASS GUI backup flow: native builder, pinned fallback, refusal, corrupt transaction and consent propagation.'
