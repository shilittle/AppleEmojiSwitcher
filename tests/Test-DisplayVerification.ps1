$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\lib\Verify-Display.ps1')

function Assert-RejectedManifest {
    param($Render, [string]$Reason)
    try {
        $null = Get-AesDisplaySampleMatrix -Render $Render -Target $target -Rows $rows -Sizes $sizes
    } catch {
        if (-not $_.Exception.Message.StartsWith($Reason, [StringComparison]::Ordinal)) { throw }
        return
    }
    throw "Accepted invalid manifest: $Reason"
}

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$root = Join-Path $tempRoot ('aes-display-test-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
try {
    $target = Join-Path $root 'target.ttf'
    $alias = Join-Path $root 'alias.ttf'
    $copy = Join-Path $root 'copy.ttf'
    [IO.File]::WriteAllText($target, 'Font identity fixture')
    [void](New-Item -Path $alias -ItemType HardLink -Value $target)
    [IO.File]::Copy($target, $copy)

    $rows = @("heart`t2764 FE0F", "keycap`t0023 FE0F 20E3")
    $sizes = @(16, 32, 64)
    $images = @(foreach ($size in $sizes) {
        @{ size = $size; inkPixels = 15; visibleGlyphCount = 1; visibleGlyphIndices = @(42) }
    })
    $valid = @{
        status = 'passed'
        fontMatched = $true
        fontmatch = @{ mode = 'system'; exact = $true; facePath = $alias }
        items = @(
            @{ id = 'keycap'; codepoints = '23 FE0F 20E3'; images = @($images[2], $images[0], $images[1]) }
            @{ id = 'heart'; codepoints = '2764 FE0F'; images = $images }
        )
    } | ConvertTo-Json -Depth 6

    $matrix = Get-AesDisplaySampleMatrix -Render ($valid | ConvertFrom-Json) -Target $target -Rows $rows -Sizes $sizes
    if ($matrix.Count -ne 2 -or $matrix['keycap'][32].size -ne 32) { throw 'Could not index the complete matrix.' }

    $render = $valid | ConvertFrom-Json
    $render.fontmatch.facePath = $copy
    Assert-RejectedManifest $render '系统实绘使用了其他字体文件'

    $render = $valid | ConvertFrom-Json
    $render.items[0] = $render.items[1]
    Assert-RejectedManifest $render '样本 ID 或码位不符'

    $render = $valid | ConvertFrom-Json
    $render.items[0].codepoints = '23 FE0F 20E2'
    Assert-RejectedManifest $render '样本 ID 或码位不符'

    $render = $valid | ConvertFrom-Json
    $render.items[0].images[0].size = 16
    Assert-RejectedManifest $render '字号验收不完整'

    $render = $valid | ConvertFrom-Json
    $render.items[0].images[0].size = 48
    Assert-RejectedManifest $render '字号验收不完整'

    $systemFont = Join-Path $env:WINDIR 'Fonts\seguiemj.ttf'
    $state = @{ Status='Installed'; CurrentHash=(Get-FileHash $systemFont).Hash.ToLowerInvariant() }
    $package = Split-Path -Parent $PSScriptRoot
    function Get-AesDisplaySampleMatrix { throw 'test matrix failure' }
    $failure = Invoke-AesDisplayVerification -PackageRoot $package -State $state -OutputRoot $root
    $report = [IO.File]::ReadAllText($failure.ReportPath) | ConvertFrom-Json
    if ($report.status -ne 'failed' -or $report.error -ne 'test matrix failure' -or
        $report.fontSha256 -ne $state.CurrentHash -or $report.windowsBuild -ne (Get-AesDisplayWindowsBuild) -or
        $report.rendererSha256 -ne (Get-FileHash (Join-Path $package 'bin\EmojiRender.exe')).Hash) {
        throw 'Failed verification missing the diagnostic or current identity.'
    }

    Write-Output 'Display verification manifest checks passed.'
} finally {
    if (([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($root)) + [IO.Path]::DirectorySeparatorChar) -ne $tempRoot) {
        throw "Unexpected test directory: $root"
    }
    Remove-Item -LiteralPath $root -Recurse -Force
}
