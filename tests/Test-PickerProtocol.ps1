param([string]$ControllerPath)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$controller = if ($ControllerPath) { [IO.Path]::GetFullPath($ControllerPath) } else { Join-Path $root 'bin\PanelController.exe' }
$marker = [string][char]0x9762 + [char]0x677f + [char]::ConvertFromUtf32(0x1FAEB)
$registryPath = 'Software\AppleEmojiSwitcher\Tests\PickerProtocol-' + [Guid]::NewGuid().ToString('N')
$localAppData = Join-Path ([IO.Path]::GetTempPath()) ('AES-PickerProtocol-' + [Guid]::NewGuid().ToString('N'))
foreach ($codePage in @(936, 1252, 65001)) {
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $controller
    $info.Arguments = 'status --' + $marker + ' --json'
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.StandardOutputEncoding = [Text.Encoding]::GetEncoding($codePage)
    $info.EnvironmentVariables['LOCALAPPDATA'] = $localAppData
    $info.EnvironmentVariables['AES_PICKER_TEST_MODE'] = '1'
    $info.EnvironmentVariables['AES_PICKER_TEST_REGISTRY_PATH'] = $registryPath
    $process = [Diagnostics.Process]::Start($info)
    try {
        $raw = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        if ($process.ExitCode -ne 1) { throw 'Invalid argument must fail' }
        foreach ($character in $raw.ToCharArray()) {
            if ([int]$character -gt 127) { throw 'Machine protocol must be ASCII-safe' }
        }
        $result = $raw | ConvertFrom-Json
        if ($result.success -or $result.failureReason -ne 'invalid_argument') { throw 'Incorrect failure result' }
        if (-not $result.message.EndsWith('--' + $marker)) { throw ('Chinese/emoji JSON roundtrip failed for code page ' + $codePage) }
        if ($result.installedVersion -isnot [string] -or $result.runningVersion -isnot [string]) { throw 'Version fields must be strings' }
    }
    finally { $process.Dispose() }
}
'PASS picker protocol: Chinese and supplementary-plane emoji roundtrip through CP936, CP1252 and UTF-8.'
