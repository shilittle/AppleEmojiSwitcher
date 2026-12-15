function Test-AesDisplayFontIdentity {
    param([string]$ExpectedPath, [string]$FacePath)

    if ([string]::IsNullOrWhiteSpace($FacePath) -or -not [IO.Path]::IsPathRooted($FacePath)) { return $false }
    if (-not ('AppleEmojiSwitcher.DisplayFontIdentity' -as [type])) {
        Add-Type -Language CSharp -ErrorAction Stop -TypeDefinition @'
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace AppleEmojiSwitcher
{
    public static class DisplayFontIdentity
    {
        private const int FileIdInfo = 18;

        [StructLayout(LayoutKind.Sequential)]
        private struct FileId
        {
            public ulong VolumeSerialNumber;
            public ulong Low;
            public ulong High;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int infoClass,
            out FileId id, uint size);

        private static FileId ReadId(string path)
        {
            using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                FileId id;
                if (!GetFileInformationByHandleEx(stream.SafeFileHandle, FileIdInfo, out id, (uint)Marshal.SizeOf(typeof(FileId))))
                    throw new Win32Exception(Marshal.GetLastWin32Error(), path);
                return id;
            }
        }

        public static bool IsSameFile(string expectedPath, string facePath)
        {
            FileId expected = ReadId(expectedPath);
            FileId face = ReadId(facePath);
            return expected.VolumeSerialNumber == face.VolumeSerialNumber && expected.Low == face.Low && expected.High == face.High;
        }
    }
}
'@
    }
    return [AppleEmojiSwitcher.DisplayFontIdentity]::IsSameFile($ExpectedPath, $FacePath)
}

function Get-AesDisplaySampleMatrix {
    param($Render, [string]$Target, [string[]]$Rows, [int[]]$Sizes)

    if ($Render.status -cne 'passed' -or $Render.fontMatched -ne $true -or
        $Render.fontmatch.mode -cne 'system' -or $Render.fontmatch.exact -ne $true -or
        @($Render.items).Count -ne $Rows.Count) { throw '字体显示验收没有完整通过。' }
    if (-not (Test-AesDisplayFontIdentity -ExpectedPath $Target -FacePath $Render.fontmatch.facePath)) {
        throw ('系统实绘使用了其他字体文件：' + $Render.fontmatch.facePath)
    }

    $pending = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($row in $Rows) {
        $id, $codepoints = $row.Split("`t")
        $pending.Add($id, (($codepoints.Split(' ') | ForEach-Object { [Convert]::ToInt32($_, 16).ToString('X') }) -join ' '))
    }
    $matrix = @{}
    foreach ($item in $Render.items) {
        $id = [string]$item.id
        if (-not $pending.ContainsKey($id) -or $item.codepoints -cne $pending[$id]) {
            throw ('样本 ID 或码位不符：' + $id)
        }
        [void]$pending.Remove($id)
        if (@($item.images).Count -ne $Sizes.Count) { throw ('字号验收不完整：' + $id) }
        $bySize = @{}
        foreach ($image in $item.images) {
            if ($image.size -notin $Sizes -or $bySize.ContainsKey([int]$image.size)) {
                throw ('字号验收不完整：' + $id)
            }
            if ($image.inkPixels -le 0) { throw ('表情显示为空：' + $id) }
            if (@($image.visibleGlyphIndices).Count -ne $image.visibleGlyphCount) { throw ('实绘字形指标不完整：' + $id) }
            $bySize[[int]$image.size] = $image
        }
        $matrix[$id] = $bySize
    }
    return $matrix
}

function Get-AesDisplayWindowsBuild {
    $version = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name CurrentBuildNumber,UBR -ErrorAction Stop
    return ('{0}.{1}' -f $version.CurrentBuildNumber, $version.UBR)
}

function Invoke-AesDisplayVerification {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$PackageRoot,
        [Parameter(Mandatory=$true)]$State,
        [string]$OutputRoot
    )
    $result = @{ Status='failed'; Message=''; ReportPath=$null; Warnings=@() }
    $report = $null
    try {
        if ($State.Status -ne 'Installed') { throw '只有系统文件已替换后才能进行显示验收。' }
        $target = Join-Path ([Environment]::GetFolderPath('Windows')) 'Fonts\seguiemj.ttf'
        $before = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($before -ne ([string]$State.CurrentHash).ToLowerInvariant()) { throw '字体在验证前发生变化，请重新检测。' }
        $windowsBuild = Get-AesDisplayWindowsBuild
        if ([string]::IsNullOrWhiteSpace($OutputRoot)) {
            $OutputRoot = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'AppleEmojiSwitcher\verification'
        }
        $directory = Join-Path $OutputRoot ([guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($directory)
        $requests = Join-Path $directory 'requests.tsv'
        $rows = @(
            "face`t1F600", "skin_zwj`t1F468 1F3FD 200D 1F4BB", "flag`t1F1E8 1F1F3",
            "keycap`t0023 FE0F 20E3", "heart_emoji`t2764 FE0F", "heart_text`t2764 FE0E",
            "female`t2640 FE0F", "medical`t2695 FE0F", "black_flag`t1F3F4",
            "england`t1F3F4 E0067 E0062 E0065 E006E E0067 E007F",
            "scotland`t1F3F4 E0067 E0062 E0073 E0063 E0074 E007F",
            "wales`t1F3F4 E0067 E0062 E0077 E006C E0073 E007F"
        )
        $sizes = @(16, 32, 64)
        [IO.File]::WriteAllLines($requests, $rows, (New-Object Text.UTF8Encoding($false)))
        $renderer = Join-Path $PackageRoot 'bin\EmojiRender.exe'
        if (-not (Test-Path -LiteralPath $renderer -PathType Leaf)) { throw '随包字体渲染组件缺失。' }
        $rendererHash = (Get-FileHash -LiteralPath $renderer -Algorithm SHA256).Hash.ToLowerInvariant()
        $report = @{
            schemaVersion = 1
            status = 'failed'
            fontSha256 = $before
            windowsBuild = $windowsBuild
            rendererSha256 = $rendererHash
            verifiedUtc = [DateTime]::UtcNow.ToString('o')
            renderer = 'DirectWrite/Direct2D system collection'
        }
        $info = New-Object Diagnostics.ProcessStartInfo
        $info.FileName = $renderer
        $info.Arguments = '--font @system --requests "' + $requests + '" --out "' + $directory + '" --sizes ' + ($sizes -join ',')
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $process = New-Object Diagnostics.Process
        $process.StartInfo = $info
        try {
            [void]$process.Start()
            $stdout = $process.StandardOutput.ReadToEndAsync()
            $stderr = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit(120000)) {
                $process.Kill()
                throw '字体显示验收超时。'
            }
            if ($process.ExitCode -ne 0) { throw ('字体显示验收失败：' + $stderr.Result) }
        } finally {
            $process.Dispose()
        }
        $manifest = Join-Path $directory 'render.json'
        $render = Get-Content -LiteralPath $manifest -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        $matrix = Get-AesDisplaySampleMatrix -Render $render -Target $target -Rows $rows -Sizes $sizes
        $warnings = New-Object 'System.Collections.Generic.List[string]'
        $tagFlags = @('england','scotland','wales')
        foreach ($item in $render.items) {
            $id = $item.id
            foreach ($size in $sizes) {
                $image = $matrix[$id][$size]
                if ($image.visibleGlyphCount -ne 1) { $warnings.Add('组合显示被拆开：' + $id) }
                if ($id -eq 'heart_text') {
                    if ($image.colorPixels -ne 0) { $warnings.Add('文字形态的心形符号存在颜色差异。') }
                } elseif ($id -ne 'black_flag' -and $id -notin $tagFlags -and $image.colorPixels -le 0) { $warnings.Add('彩色表情没有颜色：' + $id) }
            }
        }
        foreach ($id in $tagFlags) {
            foreach ($size in $sizes) {
                $baseIds = $matrix['black_flag'][$size].visibleGlyphIndices -join ','
                if (($matrix[$id][$size].visibleGlyphIndices -join ',') -eq $baseIds) {
                    $warnings.Add('地区旗显示为黑旗：' + $id)
                    break
                }
            }
        }
        $after = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($before -ne $after) { throw '字体在验证过程中发生变化，请重新检测。' }
        $status = if ($warnings.Count) { 'passed_with_warnings' } else { 'passed' }
        $report.status = $status
        $report.warnings = @($warnings)
        $report.compatibilityPolicy = 'warn-on-local-display-differences-v1'
        $report.images = $rows.Count * $sizes.Count
        $report.manifest = $manifest
        $result.Status = $status
        $result.Warnings = @($warnings)
        $result.Message = if ($warnings.Count) { '系统字体已替换，基本显示验证通过；局部兼容性差异已保留为提示，详见报告。' } else { '系统字体已替换，彩色表情、组合和文字形态均通过显示验收。' }
    } catch {
        $result.Message = $_.Exception.Message
        if ($null -ne $report) { $report.error = $result.Message }
    }
    if ($null -ne $report) {
        $reportPath = Join-Path $directory 'display-verification.json'
        [IO.File]::WriteAllText($reportPath, ($report | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
        $result.ReportPath = $reportPath
    }
    return $result
}
