[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$Installer
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

function Get-TestSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)

    $stream = [IO.File]::OpenRead($Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $sha.Dispose()
        $stream.Dispose()
    }
}

function Invoke-TestSetup {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$Arguments
    )

    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $FilePath
    $info.Arguments = $Arguments
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $info
    try {
        if (-not $process.Start()) {
            throw 'Could not start installer.'
        }
        if (-not $process.WaitForExit(180000)) {
            throw 'Installer timed out.'
        }
        return $process.ExitCode
    }
    finally {
        $process.Dispose()
    }
}

$installerPath = [IO.Path]::GetFullPath($Installer)
$base = Join-Path ([IO.Path]::GetTempPath()) ('aes-offline-installer-smoke-' + [Guid]::NewGuid().ToString('N'))
$target = Join-Path $base ('offline ' + [string][char]0x79BB + [string][char]0x7EBF + ' ' + [string][char]0x03A9 + [char]::ConvertFromUtf32(0x1F604))
$arguments = '/S /NOSHORTCUTS /NOREGISTRY /D={0}' -f $target
$lock = $null
try {
    [IO.Directory]::CreateDirectory($base) | Out-Null
    if ((Invoke-TestSetup -FilePath $installerPath -Arguments $arguments) -ne 0) {
        throw 'Isolated installation failed.'
    }

    $owner = Join-Path $target 'installer-owner.txt'
    $payloadFile = Join-Path $target 'AppleEmojiSwitcher.exe'
    $controller = Join-Path $target 'bin\PanelController.exe'
    $font = Join-Path $target 'resources\font\AppleColorEmoji-Windows.ttf'
    foreach ($path in @($owner, $payloadFile, (Join-Path $target 'AppleEmojiSwitcher.ps1'), $controller, $font, (Join-Path $target 'uninstall.exe'))) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw ("Isolated installation missed file: {0}" -f $path)
        }
    }
    $manifest = [IO.File]::ReadAllText((Join-Path $target 'installer-manifest.json')) | ConvertFrom-Json
    foreach ($entry in $manifest.files) {
        $installedFile = Join-Path $target $entry.path
        if (([IO.FileInfo]$installedFile).Length -ne $entry.size -or (Get-TestSha256 $installedFile) -ne $entry.sha256) {
            throw ('Installed payload does not match its manifest: ' + $entry.path)
        }
    }
    $ownerText = [IO.File]::ReadAllText($owner, [Text.Encoding]::Unicode)
    if ($ownerText -notmatch [Regex]::Escape("path=$target")) {
        throw 'UTF-16LE owner marker did not preserve the non-ACP install path.'
    }
    $controllerBefore = Get-TestSha256 -Path $controller
    # Run a separate uninstaller copy with an explicit target so the exit code
    # belongs to the removal operation, rather than its asynchronous self-copy.
    $uninstaller = Join-Path $base 'test-uninstall.exe'
    [IO.File]::Copy((Join-Path $target 'uninstall.exe'), $uninstaller)
    $uninstallArguments = '/S _?={0}' -f $target
    $sentinel = Join-Path $target 'user-kept.txt'
    [IO.File]::WriteAllText($sentinel, 'keep', (New-Object Text.UTF8Encoding($false)))

    # FileShare.Read denies the installer/uninstaller's exclusive GENERIC_WRITE
    # preflight.  Both failed operations must happen before any owned or user
    # state is removed or overwritten.
    $lock = New-Object IO.FileStream($payloadFile, ([IO.FileMode]::Open), ([IO.FileAccess]::Read), ([IO.FileShare]::Read))
    if ((Invoke-TestSetup -FilePath $installerPath -Arguments $arguments) -eq 0) {
        throw 'Locked update unexpectedly succeeded.'
    }
    if ((Get-TestSha256 -Path $controller) -ne $controllerBefore -or -not (Test-Path -LiteralPath $sentinel -PathType Leaf)) {
        throw 'Locked update performed a partial write.'
    }
    if ((Invoke-TestSetup -FilePath $uninstaller -Arguments $uninstallArguments) -eq 0) {
        throw 'Locked uninstall unexpectedly succeeded.'
    }
    if (-not (Test-Path -LiteralPath $owner -PathType Leaf) -or -not (Test-Path -LiteralPath $sentinel -PathType Leaf)) {
        throw 'Locked uninstall performed a partial deletion.'
    }
    $lock.Dispose()
    $lock = $null

    if ((Invoke-TestSetup -FilePath $installerPath -Arguments $arguments) -ne 0) { throw 'Unlocked upgrade failed.' }
    if ((Invoke-TestSetup -FilePath $installerPath -Arguments ('/S /NOREGISTRY /D={0}' -f $target)) -eq 0) { throw 'Isolation flag transition was accepted.' }
    $ownerTextAfter = [IO.File]::ReadAllText($owner, [Text.Encoding]::Unicode)
    if ($ownerTextAfter -ne $ownerText) { throw 'Rejected flag transition modified ownership.' }

    & (Join-Path $PSScriptRoot 'Test-OfflineResources.ps1') -PackageRoot $target

    if ((Invoke-TestSetup -FilePath $uninstaller -Arguments $uninstallArguments) -ne 0) {
        throw 'Unlocked uninstall failed.'
    }
    if (-not (Test-Path -LiteralPath $sentinel -PathType Leaf)) {
        throw 'Uninstall deleted an unknown user file.'
    }
    foreach ($path in @($owner, $payloadFile, $controller, (Join-Path $target 'uninstall.exe'))) {
        if (Test-Path -LiteralPath $path) {
            throw ("Uninstall did not remove its file: {0}" -f $path)
        }
    }
    Write-Output 'Offline installer isolated ownership, Unicode path, lock preflight, and uninstall smoke: PASS'
}
finally {
    if ($null -ne $lock) {
        $lock.Dispose()
    }
    if (Test-Path -LiteralPath $base -PathType Container) {
        $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
        if (-not [IO.Path]::GetFullPath($base).StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe smoke cleanup path.' }
        [IO.Directory]::Delete($base, $true)
    }
}
