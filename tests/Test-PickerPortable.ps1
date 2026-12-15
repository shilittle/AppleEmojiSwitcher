param(
    [string]$ControllerPath
)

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

function Get-TestSha256 {
    param([string]$Path)
    $hash = [Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::OpenRead($Path)
    try { return [BitConverter]::ToString($hash.ComputeHash($stream)).Replace('-', '') }
    finally { $stream.Dispose(); $hash.Dispose() }
}

function Invoke-ControllerJson {
    param([Parameter(Mandatory = $true)][string]$Controller, [Parameter(Mandatory = $true)][string[]]$Arguments)
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $Controller
    $info.Arguments = [string]::Join(' ', $Arguments)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($info)
    try {
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        $text = $stdout.Trim()
        if ([string]::IsNullOrWhiteSpace($text)) { throw ('controller returned no JSON for ' + ($Arguments -join ' ')) }
        try { $payload = $text | ConvertFrom-Json -ErrorAction Stop }
        catch { throw ('controller returned invalid JSON for ' + ($Arguments -join ' ') + ': ' + $text) }
        if (-not [string]::IsNullOrWhiteSpace($stderr)) { throw ('controller wrote unexpected stderr: ' + $stderr.Trim()) }
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Payload = $payload; Raw = $text }
    }
    finally { $process.Dispose() }
}

function Assert-ControllerResult {
    param($Result, [bool]$Success, [string]$Command, [string]$Message)
    Assert-Equal ([bool]$Result.Payload.success) $Success ($Message + ' success')
    Assert-Equal ([string]$Result.Payload.command) $Command ($Message + ' command')
    Assert-Equal ($Result.ExitCode -eq 0) $Success ($Message + ' exit code')
}

function Invoke-StartupToggleHarness {
    param([Parameter(Mandatory = $true)][string]$Harness)
    $output = & $Harness 2>&1
    $code = $LASTEXITCODE
    $text = ($output | Out-String).Trim()
    if ($code -ne 0 -or $text -ne 'PASS') { throw ('startup toggle harness failed: ' + $text) }
}

function Wait-For {
    param([Parameter(Mandatory = $true)][scriptblock]$Condition, [int]$TimeoutMilliseconds = 15000)
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    while ($deadline.ElapsedMilliseconds -lt $TimeoutMilliseconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 150
    }
    return (& $Condition)
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$controller = if ([string]::IsNullOrWhiteSpace($ControllerPath)) { Join-Path $repoRoot 'bin\PanelController.exe' } else { [IO.Path]::GetFullPath($ControllerPath) }
$version = [IO.File]::ReadAllText((Join-Path $repoRoot 'VERSION')).Trim()
$numericVersion = $version.Split('-')[0]
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('AES-PickerPortable-' + [Guid]::NewGuid().ToString('N'))
$portableRoot = Join-Path $tempRoot 'download'
$portableController = Join-Path $portableRoot ('AppleEmojiPanel-' + $version + '.exe')
$isolatedLocalAppData = Join-Path $tempRoot 'local-app-data'
$registryPath = 'Software\AppleEmojiSwitcher\Tests\PickerPortable-' + [Guid]::NewGuid().ToString('N')
$oldLocalAppData = $env:LOCALAPPDATA
$oldMode = $env:AES_PICKER_TEST_MODE
$oldRegistry = $env:AES_PICKER_TEST_REGISTRY_PATH
$oldWait = $env:AES_PICKER_TEST_WAIT_MS
$oldTemp = $env:TEMP
$oldTmp = $env:TMP
$harnessSource = Join-Path $tempRoot 'StartupToggleHarness.cs'
$harness = Join-Path $portableRoot 'StartupToggleHarness.exe'
$compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) { $compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }

try {
    Assert-True (Test-Path -LiteralPath $controller -PathType Leaf) 'build bin\PanelController.exe before running portable test'
    # PowerShell 7 no longer exposes ReflectionOnlyLoadFrom.  Loading metadata
    # does not run this C# application's entry point or static constructors.
    $assembly = [Reflection.Assembly]::LoadFile([IO.Path]::GetFullPath($controller))
    Assert-True ($null -ne $assembly.GetManifestResourceInfo('AesPicker.Assets')) 'release controller must embed AesPicker.Assets'

    New-Item -ItemType Directory -Path $portableRoot -Force | Out-Null
    Copy-Item -LiteralPath $controller -Destination $portableController -Force
    if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) { throw 'C# compiler for startup toggle harness was not found' }
    $harnessCode = @'
using System;
using System.IO;
using System.Reflection;

internal static class StartupToggleHarness
{
    private static object Field(object value, string name)
    {
        return value.GetType().GetField(name, BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public).GetValue(value);
    }

    private static int Main()
    {
        Assembly assembly = Assembly.LoadFrom(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "PanelController.exe"));
        Type lifecycle = assembly.GetType("AesPicker.Lifecycle", true);
        MethodInfo method = lifecycle.GetMethod("ConfigureStartup", BindingFlags.Static | BindingFlags.NonPublic);
        if (method == null) return 2;
        bool[] values = new bool[] { false, true, false, true };
        for (int i = 0; i < values.Length; i++)
        {
            object result = method.Invoke(null, new object[] { values[i] });
            if (!Convert.ToBoolean(Field(result, "Success")) || !Convert.ToBoolean(Field(result, "Running"))) return 1;
        }
        Console.WriteLine("PASS");
        return 0;
    }
}
'@
    [IO.File]::WriteAllText($harnessSource, $harnessCode, (New-Object Text.UTF8Encoding($false)))
    & $compiler /nologo /target:exe ("/out:" + $harness) $harnessSource
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $harness -PathType Leaf)) { throw 'startup toggle harness build failed' }
    $env:LOCALAPPDATA = $isolatedLocalAppData
    $env:AES_PICKER_TEST_MODE = '1'
    $env:AES_PICKER_TEST_REGISTRY_PATH = $registryPath
    $env:AES_PICKER_TEST_WAIT_MS = '8000'
    $env:TEMP = $tempRoot
    $env:TMP = $tempRoot

    # Double-click behavior has no command-line arguments.  Start-Process is
    # hidden for the test host; the panel itself follows its existing show
    # contract.  The test namespace prevents it from touching a real session.
    $bareProcess = Start-Process -FilePath $portableController -WorkingDirectory $portableRoot -WindowStyle Hidden -PassThru
    try {
        Assert-True (Wait-For -Condition {
            $bareStatus = Invoke-ControllerJson -Controller $portableController -Arguments @('status', '--json')
            return $bareStatus.ExitCode -eq 0 -and $bareStatus.Payload.ready -and $bareStatus.Payload.runningVersion -eq $numericVersion
        }) 'bare renamed EXE did not start a ready panel'
        $bareDisable = Invoke-ControllerJson -Controller $portableController -Arguments @('disable', '--json')
        Assert-ControllerResult $bareDisable $true 'disable' 'bare renamed EXE stops through the normal lifecycle'
        Assert-True (Wait-For -Condition { $bareProcess.Refresh(); return $bareProcess.HasExited }) 'bare renamed EXE did not exit after disable'
    }
    finally { $bareProcess.Dispose() }

    # Emulate an old loose installation.  It is deliberately unmanifested, so
    # embedded status must not accept it before this renamed release upgrades it.
    $installedRoot = Join-Path $isolatedLocalAppData 'AppleEmojiSwitcher\panel'
    New-Item -ItemType Directory -Path (Join-Path $installedRoot 'picker-data\images') -Force | Out-Null
    Copy-Item -LiteralPath $controller -Destination (Join-Path $installedRoot 'PanelController.exe') -Force
    [IO.File]::WriteAllText((Join-Path $installedRoot 'picker-data\catalog.tsv'), 'legacy-data', (New-Object Text.UTF8Encoding($false)))

    $before = Invoke-ControllerJson -Controller $portableController -Arguments @('status', '--json')
    Assert-ControllerResult $before $true 'status' 'embedded status before legacy update'
    Assert-Equal ([string]$before.Payload.state) 'uninstalled' 'unmanifested loose payload is not trusted as an embedded install'

    $enabled = Invoke-ControllerJson -Controller $portableController -Arguments @('enable', '--json')
    Assert-ControllerResult $enabled $true 'enable' 'renamed embedded release installs and starts'
    Assert-True ([bool]$enabled.Payload.installed) 'enable reports installed'
    Assert-True ([bool]$enabled.Payload.enabled) 'enable reports enabled'
    Assert-Equal $enabled.Payload.installedVersion $numericVersion 'enable reports the installed single-file version'
    Assert-Equal $enabled.Payload.runningVersion $numericVersion 'enable reports the version that owns the session'

    $installedController = Join-Path $installedRoot 'PanelController.exe'
    Assert-True (Test-Path -LiteralPath $installedController -PathType Leaf) 'installed controller exists'
    Assert-Equal (Get-TestSha256 $installedController) (Get-TestSha256 $portableController) 'enable copied the actual renamed executable'
    $manifest = Get-Content -LiteralPath (Join-Path $installedRoot 'install-manifest.txt')
    Assert-True ($manifest -contains 'PanelController.exe') 'embedded installation owns its fixed controller'
    Assert-True (-not ($manifest -match '^picker-data\\')) 'embedded installation manifest tracks no loose payload'
    Assert-Equal ([IO.File]::ReadAllText((Join-Path $installedRoot 'picker-data\catalog.tsv'))) 'legacy-data' 'legacy loose files were not deleted as owned data'

    $installedHarness = Join-Path $installedRoot 'StartupToggleHarness.exe'
    Copy-Item -LiteralPath $harness -Destination $installedHarness -Force
    Invoke-StartupToggleHarness -Harness $installedHarness

    $status = Invoke-ControllerJson -Controller $portableController -Arguments @('status', '--json')
    Assert-ControllerResult $status $true 'status' 'embedded status after installation'
    Assert-Equal ([string]$status.Payload.state) 'running' 'embedded controller reports ready running session'

    # A downloader may be kept in the managed panel directory under its public
    # release name.  Its directory matches installRoot, but its actual path is
    # distinct from the fixed controller and therefore must still perform an
    # update instead of validating the stale fixed executable.
    $pauseForInPlaceUpdate = Invoke-ControllerJson -Controller $portableController -Arguments @('disable', '--json')
    Assert-ControllerResult $pauseForInPlaceUpdate $true 'disable' 'stop before in-place renamed release update'
    $inPlaceRelease = Join-Path $installedRoot ('AppleEmojiPanel-' + $version + '.exe')
    Copy-Item -LiteralPath $portableController -Destination $inPlaceRelease -Force
    [IO.File]::WriteAllBytes($installedController, (New-Object byte[] 32))
    $malformed = Invoke-ControllerJson -Controller $portableController -Arguments @('status', '--json')
    Assert-ControllerResult $malformed $true 'status' 'malformed installed controller status'
    Assert-True (-not [bool]$malformed.Payload.installed) 'malformed controller is not trusted as installed'
    Assert-Equal ([string]$malformed.Payload.state) 'uninstalled' 'malformed controller reports uninstalled state'
    $inPlaceEnable = Invoke-ControllerJson -Controller $inPlaceRelease -Arguments @('enable', '--json')
    Assert-ControllerResult $inPlaceEnable $true 'enable' 'renamed embedded EXE inside install root replaces stale fixed controller'
    Assert-Equal (Get-TestSha256 $installedController) (Get-TestSha256 $inPlaceRelease) 'in-place renamed EXE copied itself to fixed controller'

    $uninstall = Invoke-ControllerJson -Controller $installedController -Arguments @('uninstall', '--json')
    Assert-ControllerResult $uninstall $true 'uninstall' 'installed controller schedules self cleanup'
    Assert-Equal ([string]$uninstall.Payload.state) 'uninstall_scheduled' 'installed controller uses delayed self cleanup'
    Assert-True (Wait-For -Condition { -not (Test-Path -LiteralPath $installedController) }) 'self cleanup did not remove manifest-owned controller'
    Assert-True (Test-Path -LiteralPath $inPlaceRelease -PathType Leaf) 'self cleanup preserved renamed release outside the manifest'
    Assert-Equal ([IO.File]::ReadAllText((Join-Path $installedRoot 'picker-data\catalog.tsv'))) 'legacy-data' 'uninstall preserves legacy loose data'

    'PASS picker portable: embedded resource, bare renamed EXE, legacy loose update, owned manifest and self cleanup.'
}
finally {
    if ($env:AES_PICKER_TEST_REGISTRY_PATH -eq $registryPath -and (Test-Path -LiteralPath $portableController -PathType Leaf)) {
        try { Invoke-ControllerJson -Controller $portableController -Arguments @('disable', '--json') | Out-Null } catch { }
    }
    try { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($registryPath, $false) } catch { }
    if ($null -eq $oldLocalAppData) { Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue } else { $env:LOCALAPPDATA = $oldLocalAppData }
    if ($null -eq $oldMode) { Remove-Item Env:AES_PICKER_TEST_MODE -ErrorAction SilentlyContinue } else { $env:AES_PICKER_TEST_MODE = $oldMode }
    if ($null -eq $oldRegistry) { Remove-Item Env:AES_PICKER_TEST_REGISTRY_PATH -ErrorAction SilentlyContinue } else { $env:AES_PICKER_TEST_REGISTRY_PATH = $oldRegistry }
    if ($null -eq $oldWait) { Remove-Item Env:AES_PICKER_TEST_WAIT_MS -ErrorAction SilentlyContinue } else { $env:AES_PICKER_TEST_WAIT_MS = $oldWait }
    $env:TEMP = $oldTemp
    $env:TMP = $oldTmp
    $tempBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    $tempFull = [IO.Path]::GetFullPath($tempRoot)
    if ($tempFull.StartsWith($tempBase, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $tempFull)) {
        try { [IO.Directory]::Delete($tempFull, $true) } catch { }
    }
}
