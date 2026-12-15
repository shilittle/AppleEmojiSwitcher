Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    if ($Actual -ne $Expected) { throw ('{0}: actual={1}; expected={2}' -f $Message, $Actual, $Expected) }
}

function Invoke-ControllerJson {
    param([Parameter(Mandatory = $true)][string]$Controller, [Parameter(Mandatory = $true)][string[]]$Arguments)
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $Controller
    $info.Arguments = $Arguments -join ' '
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($info)
    try {
        $text = $process.StandardOutput.ReadToEnd().Trim()
        $stderr = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        if ([string]::IsNullOrWhiteSpace($text)) { throw ('controller returned no JSON for ' + ($Arguments -join ' ') + ': ' + $stderr) }
        try { $payload = $text | ConvertFrom-Json -ErrorAction Stop }
        catch { throw ('controller returned invalid JSON for ' + ($Arguments -join ' ') + ': ' + $text) }
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Payload = $payload; Raw = $text }
    }
    finally { $process.Dispose() }
}

function Assert-ControllerResult {
    param($Result, [bool]$Success, [string]$Command, [string]$Message)
    Assert-Equal ([bool]$Result.Payload.success) $Success ($Message + ' success')
    Assert-Equal ([string]$Result.Payload.command) $Command ($Message + ' command')
    Assert-Equal ([int]$Result.Payload.injectedCount) 0 ($Message + ' has no injection')
    Assert-Equal ([string]$Result.Payload.manualAcceptance) 'pending' ($Message + ' preserves manual acceptance')
    Assert-Equal ($Result.ExitCode -eq 0) $Success ($Message + ' exit code')
}

function Invoke-StartupHarness {
    param([Parameter(Mandatory = $true)][string]$Harness, [Parameter(Mandatory = $true)][bool]$Enabled)
    $output = & $Harness $(if ($Enabled) { 'enable' } else { 'disable' }) 2>&1
    $code = $LASTEXITCODE
    $parts = (($output | Out-String).Trim() -split '\|', 6)
    if ($parts.Count -ne 6) { throw ('startup harness returned invalid output: ' + ($output | Out-String)) }
    return [pscustomobject]@{
        ExitCode = $code
        Success = [bool]::Parse($parts[0])
        Command = $parts[1]
        State = $parts[2]
        Enabled = [bool]::Parse($parts[3])
        Running = [bool]::Parse($parts[4])
        FailureReason = $parts[5]
    }
}

function Assert-StartupResult {
    param($Result, [bool]$Success, [string]$State, [string]$Message)
    Assert-Equal $Result.Success $Success ($Message + ' success')
    Assert-Equal $Result.Command 'configure_startup' ($Message + ' command')
    Assert-Equal $Result.State $State ($Message + ' state')
    Assert-Equal ($Result.ExitCode -eq 0) $Success ($Message + ' exit code')
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$version = [IO.File]::ReadAllText((Join-Path $repoRoot 'VERSION')).Trim().Split('-')[0]
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('AES-PickerLifecycle-' + [Guid]::NewGuid().ToString('N'))
$portableBin = Join-Path $tempRoot 'portable\bin'
$badBin = Join-Path $tempRoot 'bad-portable\bin'
$legacyRoot = Join-Path $tempRoot 'v1.3.0'
$isolatedLocalAppData = Join-Path $tempRoot 'local-app-data'
$registryPath = 'Software\AppleEmojiSwitcher\Tests\PickerLifecycle-' + [Guid]::NewGuid().ToString('N')
$oldLocalAppData = $env:LOCALAPPDATA
$oldMode = $env:AES_PICKER_TEST_MODE
$oldRegistry = $env:AES_PICKER_TEST_REGISTRY_PATH
$oldWait = $env:AES_PICKER_TEST_WAIT_MS
$oldUiFailure = $env:AES_PICKER_TEST_UI_FAIL
$oldLegacyStuck = $env:AES_PICKER_TEST_LEGACY_STUCK
$oldTemp = $env:TEMP
$oldTmp = $env:TMP
$portableController = $null
$harnessSource = Join-Path $tempRoot 'StartupHarness.cs'
$harness = Join-Path $portableBin 'StartupHarness.exe'
$compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) { $compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }

try {
    New-Item -ItemType Directory -Path (Join-Path $portableBin 'picker-data\images') -Force | Out-Null
    New-Item -ItemType Directory -Path $badBin -Force | Out-Null
    $portableController = Join-Path $portableBin 'PanelController.exe'
    $versionSource = Join-Path $tempRoot 'Version.cs'
    [IO.File]::WriteAllText($versionSource, ('[assembly: System.Reflection.AssemblyVersion("{0}.0")]' -f $version))
    $lifecycleSources = @(
        (Join-Path $repoRoot 'native\picker\Program.cs')
        (Join-Path $repoRoot 'native\picker\Lifecycle.cs')
        $versionSource
    )
    & $compiler /nologo /target:exe /langversion:5 /define:AES_LIFECYCLE_STUB /r:System.Windows.Forms.dll ("/out:" + $portableController) @lifecycleSources
    if ($LASTEXITCODE -ne 0) { throw 'lifecycle stub build failed' }
    Copy-Item -LiteralPath $portableController -Destination (Join-Path $badBin 'PanelController.exe')
    [IO.File]::WriteAllText((Join-Path $portableBin 'picker-data\catalog.tsv'), "unicode`tname`n😀`ttest", (New-Object Text.UTF8Encoding($false)))
    [IO.File]::WriteAllText((Join-Path $portableBin 'picker-data\images\sample.txt'), 'fixture', (New-Object Text.UTF8Encoding($false)))
    if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) { throw 'C# compiler for startup harness was not found' }
    $harnessCode = @'
using System;
using System.Reflection;

internal static class StartupHarness
{
    private static object Field(object value, string name)
    {
        return value.GetType().GetField(name, BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public).GetValue(value);
    }

    private static int Main(string[] args)
    {
        if (args == null || args.Length != 1 || (args[0] != "enable" && args[0] != "disable")) return 2;
        Assembly assembly = Assembly.LoadFrom(System.IO.Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "PanelController.exe"));
        Type lifecycle = assembly.GetType("AesPicker.Lifecycle", true);
        MethodInfo method = lifecycle.GetMethod("ConfigureStartup", BindingFlags.Static | BindingFlags.NonPublic);
        if (method == null) return 3;
        object result = method.Invoke(null, new object[] { args[0] == "enable" });
        bool success = Convert.ToBoolean(Field(result, "Success"));
        Console.WriteLine(success + "|" + Field(result, "Command") + "|" + Field(result, "State") + "|" + Field(result, "Enabled") + "|" + Field(result, "Running") + "|" + Field(result, "FailureReason"));
        return success ? 0 : 1;
    }
}
'@
    [IO.File]::WriteAllText($harnessSource, $harnessCode, (New-Object Text.UTF8Encoding($false)))
    & $compiler /nologo /target:exe ("/out:" + $harness) $harnessSource
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $harness -PathType Leaf)) { throw 'startup harness build failed' }

    $env:LOCALAPPDATA = $isolatedLocalAppData
    $env:TEMP = $tempRoot
    $env:TMP = $tempRoot
    $env:AES_PICKER_TEST_MODE = '1'
    $env:AES_PICKER_TEST_REGISTRY_PATH = $registryPath
    $env:AES_PICKER_TEST_WAIT_MS = '1500'
    Remove-Item Env:AES_PICKER_TEST_UI_FAIL -ErrorAction SilentlyContinue
    Remove-Item Env:AES_PICKER_TEST_LEGACY_STUCK -ErrorAction SilentlyContinue
    $installedRoot = Join-Path $isolatedLocalAppData 'AppleEmojiSwitcher\panel'
    $installedController = Join-Path $installedRoot 'PanelController.exe'

    $missing = Invoke-ControllerJson -Controller (Join-Path $badBin 'PanelController.exe') -Arguments @('enable', '--json')
    Assert-ControllerResult $missing $false 'enable' 'missing catalog is rejected'
    Assert-Equal ([string]$missing.Payload.failureReason) 'source_catalog_missing' 'missing catalog failure reason'

    $started = Invoke-ControllerJson -Controller $portableController -Arguments @('start', '--json')
    Assert-ControllerResult $started $true 'start' 'portable session start'
    Assert-True ($started.Payload.ready -and -not $started.Payload.installed -and -not $started.Payload.startupRegistered) 'start runs the portable panel without installing or registering it'
    Assert-Equal $started.Payload.runningVersion $version 'running portable version comes from its process'
    $shown = Invoke-ControllerJson -Controller $portableController -Arguments @('show', '--json')
    Assert-ControllerResult $shown $true 'show' 'show reuses the ready instance'
    Assert-Equal $shown.Payload.state 'show_signaled' 'show signals the existing instance'
    $startupOn = Invoke-ControllerJson -Controller $portableController -Arguments @('startup-on', '--json')
    Assert-ControllerResult $startupOn $true 'startup-on' 'register startup while running from portable path'
    Assert-True ($startupOn.Payload.ready -and $startupOn.Payload.startupRegistered) 'startup-on preserves the active panel'
    $stopped = Invoke-ControllerJson -Controller $portableController -Arguments @('stop', '--json')
    Assert-ControllerResult $stopped $true 'stop' 'stop the portable panel'
    Assert-True (-not $stopped.Payload.running -and $stopped.Payload.startupRegistered) 'stop preserves startup registration'
    $startedInstalled = Invoke-ControllerJson -Controller $portableController -Arguments @('start', '--json')
    Assert-ControllerResult $startedInstalled $true 'start' 'start the same version from the installed path'
    Assert-True (@(Get-Process -Name 'PanelController' | Where-Object { $_.Path -eq $installedController }).Count -eq 1) 'start prefers the matching installed executable'
    $startupOff = Invoke-ControllerJson -Controller $portableController -Arguments @('startup-off', '--json')
    Assert-ControllerResult $startupOff $true 'startup-off' 'remove registration while the panel is running'
    Assert-True ($startupOff.Payload.ready -and -not $startupOff.Payload.startupRegistered) 'startup-off preserves the active panel'

    $enabled = Invoke-ControllerJson -Controller $portableController -Arguments @('enable', '--json')
    Assert-ControllerResult $enabled $true 'enable' 'enable copies payload and starts stub'
    Assert-True ([bool]$enabled.Payload.installed) 'enable reports installed'
    Assert-True ([bool]$enabled.Payload.enabled) 'enable reports enabled'
    Assert-True (Test-Path -LiteralPath (Join-Path $installedRoot 'PanelController.exe') -PathType Leaf) 'controller copied into isolated local app data'
    Assert-True (Test-Path -LiteralPath (Join-Path $installedRoot 'picker-data\catalog.tsv') -PathType Leaf) 'catalog copied into isolated local app data'
    Assert-True (Test-Path -LiteralPath (Join-Path $installedRoot 'install-manifest.txt') -PathType Leaf) 'owned-file manifest written'
    $runKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($registryPath, $false)
    try {
        Assert-True ($null -ne $runKey) 'isolated test startup key was created'
        Assert-True (-not [string]::IsNullOrWhiteSpace([string]$runKey.GetValue('AppleEmojiSwitcher.PanelController', $null))) 'isolated test startup value was created'
    }
    finally { if ($null -ne $runKey) { $runKey.Dispose() } }

    $installedHarness = Join-Path $installedRoot 'StartupHarness.exe'
    Copy-Item -LiteralPath $harness -Destination $installedHarness -Force
    $startupDisabled = Invoke-StartupHarness -Harness $installedHarness -Enabled $false
    Assert-StartupResult $startupDisabled $true 'startup_disabled' 'startup checkbox disable'
    Assert-True (-not $startupDisabled.Enabled) 'startup checkbox disable reports no registration'
    Assert-True $startupDisabled.Running 'startup checkbox disable leaves current panel running'
    $runKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($registryPath, $false)
    try {
        Assert-True ($null -eq $runKey -or $null -eq $runKey.GetValue('AppleEmojiSwitcher.PanelController', $null)) 'startup checkbox disable did not leave a startup value'
    }
    finally { if ($null -ne $runKey) { $runKey.Dispose() } }

    $startupEnabled = Invoke-StartupHarness -Harness $installedHarness -Enabled $true
    Assert-StartupResult $startupEnabled $true 'startup_enabled' 'startup checkbox enable'
    Assert-True $startupEnabled.Enabled 'startup checkbox enable reports registration'
    Assert-True $startupEnabled.Running 'startup checkbox enable leaves current panel running'
    $runKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($registryPath, $false)
    try {
        Assert-True ($null -ne $runKey -and -not [string]::IsNullOrWhiteSpace([string]$runKey.GetValue('AppleEmojiSwitcher.PanelController', $null))) 'startup checkbox enable restored the startup value'
    }
    finally { if ($null -ne $runKey) { $runKey.Dispose() } }

    $status = Invoke-ControllerJson -Controller $portableController -Arguments @('status', '--json')
    Assert-ControllerResult $status $true 'status' 'status after enable'
    Assert-Equal ([string]$status.Payload.state) 'running' 'stub reports current-session running state'

    $disabled = Invoke-ControllerJson -Controller $portableController -Arguments @('disable', '--json')
    Assert-ControllerResult $disabled $true 'disable' 'disable removes startup and waits for stop'
    Assert-True (-not [bool]$disabled.Payload.enabled) 'disable reports disabled'
    $runKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($registryPath, $false)
    try {
        Assert-True ($null -eq $runKey -or $null -eq $runKey.GetValue('AppleEmojiSwitcher.PanelController', $null)) 'disable did not leave a startup value'
    }
    finally { if ($null -ne $runKey) { $runKey.Dispose() } }

    $installedCatalog = Join-Path $installedRoot 'picker-data\catalog.tsv'
    $catalogContents = [IO.File]::ReadAllBytes($installedCatalog)
    [IO.File]::Delete($installedCatalog)
    $controllerLock = [IO.File]::Open($installedController, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        $lockedStartup = Invoke-StartupHarness -Harness $harness -Enabled $true
        Assert-StartupResult $lockedStartup $false 'failed' 'startup checkbox refuses a locked installed controller'
        Assert-Equal $lockedStartup.FailureReason 'installed_controller_locked' 'locked installed controller failure reason'
    }
    finally {
        $controllerLock.Dispose()
        [IO.File]::WriteAllBytes($installedCatalog, $catalogContents)
    }

    $portableStartup = Invoke-StartupHarness -Harness $harness -Enabled $true
    Assert-StartupResult $portableStartup $true 'startup_enabled' 'portable startup checkbox enable uses the installed payload'
    Assert-True $portableStartup.Enabled 'portable startup checkbox enable reports registration'
    Assert-True (-not $portableStartup.Running) 'portable startup checkbox enable does not start a second panel'

    $env:AES_PICKER_TEST_UI_FAIL = '1'
    $startupFailure = Invoke-ControllerJson -Controller $portableController -Arguments @('enable', '--json')
    Assert-ControllerResult $startupFailure $false 'enable' 'startup failure is surfaced'
    Assert-Equal ([string]$startupFailure.Payload.failureReason) 'startup_not_ready' 'startup failure reason'
    Assert-True (-not [bool]$startupFailure.Payload.enabled) 'failed startup rolls back test startup registration'
    Remove-Item Env:AES_PICKER_TEST_UI_FAIL -ErrorAction SilentlyContinue

    $enabledAgain = Invoke-ControllerJson -Controller $portableController -Arguments @('enable', '--json')
    Assert-ControllerResult $enabledAgain $true 'enable' 'enable recovers after startup failure'
    New-Item -ItemType Directory -Path (Join-Path $installedRoot 'user-data') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $installedRoot 'user-data\keep.txt'), 'keep', (New-Object Text.UTF8Encoding($false)))

    $uninstall = Invoke-ControllerJson -Controller $installedController -Arguments @('uninstall', '--json')
    Assert-ControllerResult $uninstall $true 'uninstall' 'self uninstall is scheduled after controller exits'
    Assert-Equal ([string]$uninstall.Payload.state) 'uninstall_scheduled' 'installed controller uses delayed self cleanup'
    $deadline = (Get-Date).AddSeconds(15)
    while ((Test-Path -LiteralPath $installedController) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 150 }
    Assert-True (-not (Test-Path -LiteralPath $installedController)) 'self cleanup removed only the installed controller after exit'
    Assert-True (Test-Path -LiteralPath (Join-Path $installedRoot 'user-data\keep.txt') -PathType Leaf) 'uninstall preserved user data outside the manifest'

    $legacyArchive = Join-Path $tempRoot 'v1.3.0.zip'
    & git -C $repoRoot archive --format=zip ("--output=" + $legacyArchive) v1.3.0 -- native/picker/Lifecycle.cs native/picker/Program.cs native/picker/AssemblyInfo.cs bin/PanelController.exe
    if ($LASTEXITCODE -ne 0) { throw 'could not read the v1.3.0 release fixture' }
    Expand-Archive -LiteralPath $legacyArchive -DestinationPath $legacyRoot
    $legacyBin = Join-Path $legacyRoot 'bin'
    $releaseController = Join-Path $legacyBin 'PanelController.exe'
    $legacyData = Join-Path $legacyBin 'picker-data'
    $legacyImages = Join-Path $legacyData 'images'
    New-Item -ItemType Directory -Path $legacyImages -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $installedRoot 'picker-data\images') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $legacyData 'catalog.tsv'), 'old-catalog')
    [IO.File]::WriteAllText((Join-Path $legacyImages 'legacy.txt'), 'old-preview')
    Copy-Item -LiteralPath $releaseController -Destination $installedController
    Copy-Item -LiteralPath (Join-Path $legacyData 'catalog.tsv') -Destination $installedCatalog

    $diskVersion = Invoke-ControllerJson -Controller $portableController -Arguments @('status', '--json')
    Assert-ControllerResult $diskVersion $true 'status' 'inspect the shipped v1.3.0 executable'
    Assert-Equal $diskVersion.Payload.installedVersion '1.3.0' 'loose release is recognized from files on disk'
    Assert-Equal $diskVersion.Payload.runningVersion '' 'installed version does not imply a running panel'

    # Keep the v1.3.0 controller and its session protocol, replacing only the UI
    # stub's wait so the same fixture can exercise a non-responsive old process.
    $legacySource = Join-Path $legacyRoot 'native\picker'
    $legacyLifecycle = Join-Path $legacySource 'Lifecycle.cs'
    $legacyCode = [IO.File]::ReadAllText($legacyLifecycle)
    $legacyCode = $legacyCode.Replace('Environment.GetEnvironmentVariable("AES_PICKER_TEST_UI_FAIL")', 'string.Empty')
    $legacyCode = $legacyCode.Replace('stopEvent.WaitOne();', 'if (Environment.GetEnvironmentVariable("AES_PICKER_TEST_LEGACY_STUCK") == "1") Thread.Sleep(Timeout.Infinite); else stopEvent.WaitOne();')
    [IO.File]::WriteAllText($legacyLifecycle, $legacyCode)
    $legacySources = @($legacyLifecycle, (Join-Path $legacySource 'Program.cs'), (Join-Path $legacySource 'AssemblyInfo.cs'))
    & $compiler /nologo /target:exe /langversion:5 /define:AES_LIFECYCLE_STUB /r:System.Windows.Forms.dll ("/out:" + $releaseController) @legacySources
    if ($LASTEXITCODE -ne 0) { throw 'legacy lifecycle stub build failed' }
    $legacyEnabled = Invoke-ControllerJson -Controller $releaseController -Arguments @('enable', '--json')
    Assert-ControllerResult $legacyEnabled $true 'enable' 'legacy controller registers and starts itself'

    $legacyStatus = Invoke-ControllerJson -Controller $portableController -Arguments @('status', '--json')
    Assert-True $legacyStatus.Payload.ready 'legacy panel reports readiness on its original event'
    Assert-Equal $legacyStatus.Payload.runningVersion '1.3.0' 'status identifies the process that owns the legacy session mutex'
    $mismatch = Invoke-ControllerJson -Controller $portableController -Arguments @('start', '--json')
    Assert-ControllerResult $mismatch $false 'start' 'legacy readiness does not satisfy a new-version start'
    Assert-Equal $mismatch.Payload.failureReason 'running_version_mismatch' 'start reports the legacy resident'

    $legacyHash = (Get-FileHash -LiteralPath $installedController).Hash
    $manifestPath = Join-Path $installedRoot 'install-manifest.txt'
    $legacyManifest = [IO.File]::ReadAllText($manifestPath)
    $legacyPreview = Join-Path $installedRoot 'picker-data\images\legacy.txt'
    $userPreview = Join-Path $installedRoot 'picker-data\images\user.txt'
    $settings = Join-Path (Split-Path -Parent $installedRoot) 'preferences.json'
    [IO.File]::WriteAllText($userPreview, 'user-preview')
    [IO.File]::WriteAllText($settings, '{"continuous":true}')

    $legacyStartupOff = Invoke-ControllerJson -Controller $portableController -Arguments @('startup-off', '--json')
    Assert-ControllerResult $legacyStartupOff $true 'startup-off' 'disable legacy startup preference before test upgrade'
    $env:AES_PICKER_TEST_UI_FAIL = '1'
    try {
        $failedUpgrade = Invoke-ControllerJson -Controller $portableController -Arguments @('upgrade', '--json')
        Assert-ControllerResult $failedUpgrade $false 'upgrade' 'reject a new panel that exits before readiness'
        Assert-Equal $failedUpgrade.Payload.failureReason 'startup_not_ready' 'failed upgrade preserves readiness error'
        Assert-Equal $failedUpgrade.Payload.installedVersion '1.3.0' 'failed upgrade restores the old installed version'
        Assert-Equal $failedUpgrade.Payload.runningVersion '1.3.0' 'failed upgrade restores the old running version'
        Assert-True ($failedUpgrade.Payload.ready -and -not $failedUpgrade.Payload.startupRegistered) 'failed upgrade restores ready state and preserves startup preference'
        Assert-Equal (Get-FileHash -LiteralPath $installedController).Hash $legacyHash 'failed upgrade restores old executable bytes'
        Assert-Equal ([IO.File]::ReadAllText($manifestPath)) $legacyManifest 'failed upgrade preserves the legacy manifest'
        Assert-Equal ([IO.File]::ReadAllText($legacyPreview)) 'old-preview' 'failed upgrade preserves managed legacy files'
        Assert-Equal ([IO.File]::ReadAllText($installedCatalog)) 'old-catalog' 'failed upgrade restores a replaced data file'
        Assert-Equal ([IO.File]::ReadAllText($settings)) '{"continuous":true}' 'failed upgrade preserves settings'
    }
    finally { Remove-Item Env:AES_PICKER_TEST_UI_FAIL -ErrorAction SilentlyContinue }

    $legacyStartupOn = Invoke-ControllerJson -Controller $portableController -Arguments @('startup-on', '--json')
    Assert-ControllerResult $legacyStartupOn $true 'startup-on' 'enable startup without replacing legacy files'
    Assert-Equal $legacyStartupOn.Payload.installedVersion '1.3.0' 'startup-on leaves the legacy installation in place'
    $legacyStop = Invoke-ControllerJson -Controller $portableController -Arguments @('stop', '--json')
    Assert-ControllerResult $legacyStop $true 'stop' 'stop a legacy resident'
    $env:AES_PICKER_TEST_LEGACY_STUCK = '1'
    $stuckProcess = Start-Process -FilePath $installedController -ArgumentList @('run', '--background') -WindowStyle Hidden -PassThru
    Remove-Item Env:AES_PICKER_TEST_LEGACY_STUCK -ErrorAction SilentlyContinue
    try {
        $deadline = (Get-Date).AddSeconds(8)
        do {
            $stuckStatus = Invoke-ControllerJson -Controller $portableController -Arguments @('status', '--json')
        } until ($stuckStatus.Payload.ready -or (Get-Date) -ge $deadline)
        Assert-True $stuckStatus.Payload.ready 'unresponsive legacy fixture reached readiness before its stop is requested'
        $blockedUpgrade = Invoke-ControllerJson -Controller $portableController -Arguments @('upgrade', '--json')
        Assert-ControllerResult $blockedUpgrade $false 'upgrade' 'refuse to overwrite a legacy panel that does not stop'
        Assert-Equal $blockedUpgrade.Payload.failureReason 'stop_timeout' 'stuck legacy process reports stop timeout'
        Assert-Equal (Get-FileHash -LiteralPath $installedController).Hash $legacyHash 'stop timeout preserves the installed executable'
        Assert-Equal ([IO.File]::ReadAllText($manifestPath)) $legacyManifest 'stop timeout preserves the old manifest'
    }
    finally {
        if (-not $stuckProcess.HasExited) { $stuckProcess.Kill(); $stuckProcess.WaitForExit() }
        $stuckProcess.Dispose()
    }

    $singleController = Join-Path $tempRoot 'AppleEmojiPanel-stub.exe'
    $assetFixture = Join-Path $tempRoot 'picker-assets.fixture'
    [IO.File]::WriteAllText($assetFixture, 'embedded lifecycle fixture')
    & $compiler /nologo /target:winexe /langversion:5 /define:AES_LIFECYCLE_STUB /r:System.Windows.Forms.dll ("/out:" + $singleController) ("/resource:" + $assetFixture + ',AesPicker.Assets') @lifecycleSources
    if ($LASTEXITCODE -ne 0) { throw 'single-file lifecycle stub build failed' }
    $previewLock = [IO.File]::OpenRead($legacyPreview)
    try {
        $cleanupFailure = Invoke-ControllerJson -Controller $singleController -Arguments @('upgrade', '--json')
        Assert-ControllerResult $cleanupFailure $false 'upgrade' 'roll back when an obsolete asset cannot be removed'
        Assert-Equal $cleanupFailure.Payload.failureReason 'io_failure' 'obsolete asset lock is surfaced'
        Assert-True (-not $cleanupFailure.Payload.running -and $cleanupFailure.Payload.startupRegistered) 'failed cleanup restores the stopped state and enabled startup'
        Assert-Equal (Get-FileHash -LiteralPath $installedController).Hash $legacyHash 'failed cleanup restores the old executable'
        Assert-Equal ([IO.File]::ReadAllText($installedCatalog)) 'old-catalog' 'failed cleanup restores any already retired assets'
    }
    finally { $previewLock.Dispose() }

    $upgrade = Invoke-ControllerJson -Controller $singleController -Arguments @('upgrade', '--json')
    Assert-ControllerResult $upgrade $true 'upgrade' 'replace the old installation with a ready current panel'
    Assert-True ($upgrade.Payload.ready -and $upgrade.Payload.startupRegistered) 'successful upgrade preserves enabled startup'
    Assert-Equal $upgrade.Payload.installedVersion $version 'upgrade reports the new file version'
    Assert-Equal $upgrade.Payload.runningVersion $version 'upgrade reports the actual new resident'
    Assert-True (-not (Test-Path -LiteralPath $legacyPreview)) 'upgrade removes obsolete manifest entries after readiness'
    Assert-True (-not (Test-Path -LiteralPath $installedCatalog)) 'single-file upgrade removes the owned loose catalog'
    Assert-Equal ([IO.File]::ReadAllText($userPreview)) 'user-preview' 'upgrade preserves unlisted data in the old picker directory'
    Assert-Equal ([IO.File]::ReadAllText($settings)) '{"continuous":true}' 'upgrade preserves user settings'
    $singleStatus = Invoke-ControllerJson -Controller $portableController -Arguments @('status', '--json')
    Assert-Equal $singleStatus.Payload.installedVersion $version 'loose controller recognizes the actual embedded installation'
    Assert-Equal $singleStatus.Payload.runningVersion $version 'loose controller sees the embedded resident'
    $isolatedStop = Invoke-ControllerJson -Controller $portableController -Arguments @('stop', '--json')
    Assert-ControllerResult $isolatedStop $true 'stop' 'stop upgraded fixture before switching test namespace'

    $reparseLocalAppData = Join-Path $tempRoot 'reparse-local-app-data'
    $outside = Join-Path $tempRoot 'junction-target'
    $junction = Join-Path $reparseLocalAppData 'AppleEmojiSwitcher'
    New-Item -ItemType Directory -Path $reparseLocalAppData, $outside -Force | Out-Null
    & cmd.exe /d /c "mklink /J `"$junction`" `"$outside`"" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'could not create isolated junction fixture' }
    $env:LOCALAPPDATA = $reparseLocalAppData
    $reparse = Invoke-ControllerJson -Controller $portableController -Arguments @('enable', '--json')
    Assert-ControllerResult $reparse $false 'enable' 'reparse-point install root is rejected'
    Assert-Equal ([string]$reparse.Payload.failureReason) 'unsafe_reparse_path' 'reparse-point failure reason'
    [IO.Directory]::Delete($junction, $false)
    Assert-True (-not (Test-Path -LiteralPath $junction)) 'junction fixture was removed without traversing its target'

    'PASS picker lifecycle: isolated start/stop and startup preferences, legacy versions, readiness rollback, stuck legacy refusal, successful upgrade, self-uninstall, and reparse rejection.'
}
finally {
    if ($env:AES_PICKER_TEST_REGISTRY_PATH -eq $registryPath -and -not [string]::IsNullOrEmpty($portableController) -and (Test-Path -LiteralPath $portableController -PathType Leaf)) {
        try { & $portableController disable --json | Out-Null } catch { }
    }
    try { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($registryPath, $false) } catch { }
    if ($null -eq $oldLocalAppData) { Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue } else { $env:LOCALAPPDATA = $oldLocalAppData }
    if ($null -eq $oldMode) { Remove-Item Env:AES_PICKER_TEST_MODE -ErrorAction SilentlyContinue } else { $env:AES_PICKER_TEST_MODE = $oldMode }
    if ($null -eq $oldRegistry) { Remove-Item Env:AES_PICKER_TEST_REGISTRY_PATH -ErrorAction SilentlyContinue } else { $env:AES_PICKER_TEST_REGISTRY_PATH = $oldRegistry }
    if ($null -eq $oldWait) { Remove-Item Env:AES_PICKER_TEST_WAIT_MS -ErrorAction SilentlyContinue } else { $env:AES_PICKER_TEST_WAIT_MS = $oldWait }
    if ($null -eq $oldUiFailure) { Remove-Item Env:AES_PICKER_TEST_UI_FAIL -ErrorAction SilentlyContinue } else { $env:AES_PICKER_TEST_UI_FAIL = $oldUiFailure }
    if ($null -eq $oldLegacyStuck) { Remove-Item Env:AES_PICKER_TEST_LEGACY_STUCK -ErrorAction SilentlyContinue } else { $env:AES_PICKER_TEST_LEGACY_STUCK = $oldLegacyStuck }
    $env:TEMP = $oldTemp
    $env:TMP = $oldTmp
    $tempBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    $tempFull = [IO.Path]::GetFullPath($tempRoot)
    if ($tempFull.StartsWith($tempBase, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $tempFull)) {
        try { [IO.Directory]::Delete($tempFull, $true) } catch { }
    }
}
