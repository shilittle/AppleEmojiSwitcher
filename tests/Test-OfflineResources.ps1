[CmdletBinding()]
param([string]$PackageRoot)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$bootstrapRoot = if ([string]::IsNullOrWhiteSpace($PackageRoot)) { Split-Path -Parent $PSScriptRoot } else { [IO.Path]::GetFullPath($PackageRoot) }
. (Join-Path $bootstrapRoot 'lib\Bootstrap.ps1')
Initialize-AesPowerShellModules
$fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ('AES Offline 资源 ' + [Guid]::NewGuid().ToString('N'))
$originalLocal = $env:LOCALAPPDATA
$script:downloadCalls = 0
function Invoke-AesDownloadVerified {
    param($Uri, $Destination, $Sha256, $Size, $Progress, $Cancelled)
    $script:downloadCalls++
    throw 'Network/download boundary must not be reached by an offline package.'
}
function Assert-Offline($Condition, $Message) { if (-not $Condition) { throw $Message } }
function Assert-OfflineFailure([scriptblock]$Action, [string]$Pattern) {
    $caught = $false
    try { & $Action | Out-Null } catch {
        $caught = $true
        Assert-Offline ($_.Exception.Message -match $Pattern) ('Unexpected error: ' + $_.Exception.Message)
    }
    Assert-Offline $caught ('Expected rejection: ' + $Pattern)
}
try {
    [void][IO.Directory]::CreateDirectory($fixtureRoot)
    $env:LOCALAPPDATA = Join-Path $fixtureRoot 'local'
    $package = Join-Path $fixtureRoot 'package'
    $cache = Join-Path $fixtureRoot 'cache'
    [void][IO.Directory]::CreateDirectory($package)
    $marker = Join-Path $package 'offline-resources.json'
    [IO.File]::WriteAllText($marker, '{"schemaVersion":1,"offline":true}')
    foreach ($category in @('font', 'runtime', 'wheels', 'unicode')) {
        $folder = Join-Path $package ('resources\' + $category)
        [void][IO.Directory]::CreateDirectory($folder)
        $source = Join-Path $folder 'fixture.bin'
        [IO.File]::WriteAllBytes($source, [byte[]](1, 2, 3, 4))
        $entry = @{ filename = 'fixture.bin'; size = 4; sha256 = (Get-AesSha256 $source); url = 'https://example.invalid/not-used' }
        $path = Get-AesResourceArtifact -PackageRoot $package -CacheRoot $cache -Category $category -Entry $entry
        Assert-Offline ($path -eq $source) 'Offline payload was not returned directly.'
        Assert-Offline (-not [IO.File]::Exists((Join-Path $cache ($category + '\fixture.bin')))) 'Bundled resource was unnecessarily duplicated in cache.'
        Assert-OfflineFailure { Get-AesResourceArtifact -PackageRoot $package -CacheRoot $cache -Category $category -Entry $entry -Cancelled { $true } } '已取消'
        [IO.File]::WriteAllBytes($source, [byte[]](4, 3, 2, 1))
        Assert-OfflineFailure { Get-AesResourceArtifact -PackageRoot $package -CacheRoot $cache -Category $category -Entry $entry } '校验失败'
        [IO.File]::Delete($source)
        Assert-OfflineFailure { Get-AesResourceArtifact -PackageRoot $package -CacheRoot $cache -Category $category -Entry $entry } '缺失'
    }
    [IO.File]::WriteAllText($marker, '{"schemaVersion":1,"offline":"true"}')
    Assert-OfflineFailure { Get-AesResourceArtifact -PackageRoot $package -CacheRoot $cache -Category font -Entry $entry } '清单无效'

    # Optional bundled resources are authoritative even in a regular package.
    [IO.File]::Delete($marker)
    $optionalFont = Join-Path $package 'resources\font\fixture.bin'
    [IO.File]::WriteAllBytes($optionalFont, [byte[]](1, 2, 3, 4))
    Assert-Offline ((Get-AesResourceArtifact -PackageRoot $package -CacheRoot $cache -Category font -Entry $entry) -eq $optionalFont) 'Optional bundled resource was ignored.'
    [IO.File]::WriteAllBytes($optionalFont, [byte[]](4, 3, 2, 1))
    Assert-OfflineFailure { Get-AesResourceArtifact -PackageRoot $package -CacheRoot $cache -Category font -Entry $entry } '校验失败'

    # Reject junctions at every payload level without reading external data.
    foreach ($level in @('resources', 'category', 'file')) {
        $linkedPackage = Join-Path $fixtureRoot ('linked-' + $level)
        $linkTarget = Join-Path $fixtureRoot ('target-' + $level)
        [void][IO.Directory]::CreateDirectory($linkedPackage)
        [void][IO.Directory]::CreateDirectory($linkTarget)
        [IO.File]::WriteAllText((Join-Path $linkedPackage 'offline-resources.json'), '{"schemaVersion":1,"offline":true}')
        $relativeLink = switch ($level) { resources { 'resources' }; category { 'resources\font' }; file { 'resources\font\fixture.bin' } }
        $linkPath = Join-Path $linkedPackage $relativeLink
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $linkPath))
        New-Item -ItemType Junction -Path $linkPath -Target $linkTarget | Out-Null
        try {
            Assert-OfflineFailure { Get-AesResourceArtifact -PackageRoot $linkedPackage -CacheRoot $cache -Category font -Entry $entry } '重解析点'
        } finally { [IO.Directory]::Delete($linkPath) }
    }
    Assert-Offline ($script:downloadCalls -eq 0) 'Offline failures fell back to network.'

    # A normal package without resources retains the existing download path.
    $plainPackage = Join-Path $fixtureRoot 'plain'
    [void][IO.Directory]::CreateDirectory($plainPackage)
    Assert-OfflineFailure { Get-AesResourceArtifact -PackageRoot $plainPackage -CacheRoot $cache -Category font -Entry $entry } 'Network/download boundary'
    Assert-Offline ($script:downloadCalls -eq 1) 'Normal package lost its download fallback.'
    $script:downloadCalls = 0

    if (-not [string]::IsNullOrWhiteSpace($PackageRoot)) {
        $actualPackage = [IO.Path]::GetFullPath($PackageRoot)
        Assert-Offline ([IO.File]::Exists((Join-Path $actualPackage 'offline-resources.json'))) 'Integration package lacks the offline marker.'
        Assert-OfflineFailure { Initialize-AesResources -PackageRoot $actualPackage -CacheRoot (Join-Path $fixtureRoot 'cancel-cache') -Cancelled { $true } } '已取消'
        Assert-Offline (-not [IO.Directory]::Exists((Join-Path $env:LOCALAPPDATA 'AppleEmojiSwitcher\runtime'))) 'Cancelled bootstrap unpacked runtime.'
        $resources = Initialize-AesResources -PackageRoot $actualPackage -CacheRoot (Join-Path $fixtureRoot 'fresh-cache')
        $lock = Get-AesPackageLock -PackageRoot $actualPackage
        $font = Initialize-AesFontResource -PackageRoot $actualPackage -CacheRoot (Join-Path $fixtureRoot 'cli-cache')
        Assert-Offline ($resources.AppleFont -eq $font.AppleFont) 'GUI and CLI did not use the same bundled TTF.'
        Assert-Offline (Test-AesArtifact -Path $font.AppleFont -Sha256 $script:AesPinnedFontSha256 -Size $script:AesPinnedFontSize) 'Bundled font differs from the audited release.'
        Assert-Offline (Test-AesPrivateRuntimeImports -Python $resources.Python -Lock $lock -RuntimeRoot (Split-Path -Parent $resources.Python)) 'Bundled Python dependencies did not import at their pinned versions.'
        foreach ($entry in $lock.unicode) {
            Assert-Offline (Test-AesArtifact -Path (Join-Path $resources.UnicodeDir $entry.filename) -Sha256 $entry.sha256 -Size $entry.size) ('Unicode mismatch: ' + $entry.filename)
        }
        Assert-Offline (-not [IO.File]::Exists((Join-Path $resources.CacheRoot 'font\AppleColorEmoji-Windows.ttf'))) 'Bundled TTF was copied to a redundant cache.'
        $again = Initialize-AesResources -PackageRoot $actualPackage -CacheRoot $resources.CacheRoot
        Assert-Offline ($again.Python -eq $resources.Python) 'Runtime reuse failed.'
        foreach ($damage in @('missing','changed')) {
            $entry = $lock.unicode[0]
            $dataPath = Join-Path $resources.UnicodeDir $entry.filename
            if ($damage -eq 'missing') { [IO.File]::Delete($dataPath) }
            else {
                $bytes = [IO.File]::ReadAllBytes($dataPath)
                $bytes[0] = $bytes[0] -bxor 1
                [IO.File]::WriteAllBytes($dataPath, $bytes)
            }
            $again = Initialize-AesResources -PackageRoot $actualPackage -CacheRoot $resources.CacheRoot
            Assert-Offline (Test-AesArtifact -Path $dataPath -Sha256 $entry.sha256 -Size $entry.size) "Unicode repair failed: $damage"
        }
        Assert-Offline ($script:downloadCalls -eq 0) 'Full bootstrap attempted a download.'
        Write-Output 'PASS real offline payload: fresh runtime, pinned imports, GUI/CLI font, Unicode and cache reuse; zero download calls.'
    }
    Write-Output 'PASS offline resource boundaries: all categories, corrupt/missing payload, cancellation and invalid marker; zero download calls.'
}
finally {
    $env:LOCALAPPDATA = $originalLocal
    $resolved = [IO.Path]::GetFullPath($fixtureRoot)
    $tempPrefix = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if (-not $resolved.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe test cleanup path.' }
    if ([IO.Directory]::Exists($resolved)) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
