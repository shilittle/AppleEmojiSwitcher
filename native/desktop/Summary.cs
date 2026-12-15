using System;
using System.IO;
using System.Linq;
using System.Text;

namespace AppleEmoji
{
    internal static class Summary
    {
        private sealed class Counts
        {
            public int total { get; set; }
            public int apple { get; set; }
            public int native { get; set; }
            public int textPreserved { get; set; }
            public int missing { get; set; }
        }

        private sealed class Report
        {
            public Counts counts { get; set; }
            public Extended emoji18 { get; set; }
            public string[] warnings { get; set; }
        }
        private sealed class Extended { public Entry[] entries { get; set; } }
        private sealed class Entry { public Render windowsRendering { get; set; } }
        private sealed class Render { public bool canDisplay { get; set; } }

        internal static string Coverage(FontState state)
        {
            if (!File.Exists(state.CoveragePath))
                return state.InstallationMode == "Pinned" ? "原版模式直接使用固定字体。" : "完整字体构建后可查看本机覆盖情况。";
            var data = Backend.Json<Report>(File.ReadAllText(state.CoveragePath, Encoding.UTF8));
            var counts = data.counts;
            string text = String.Format("共 {0:N0} 个序列   ·   Apple {1:N0}   ·   Windows 补齐 {2}   ·   文字形态 {3}   ·   缺少 {4}",
                counts.total, counts.apple, counts.native, counts.textPreserved, counts.missing);
            if (data.emoji18 != null)
            {
                var list = data.emoji18.entries;
                text += String.Format("\nEmoji 18 新增项实绘匹配 {0}/{1}", list.Count(x => x.windowsRendering.canDisplay), list.Length);
            }
            return text;
        }

        internal static string Verification(FontState state)
        {
            if (!state.Installed) return state.Original ? "当前使用 Windows 原生字体" : state.Reason;
            if (!state.VerificationPassed) return "文件或权限检查未通过 · " + state.VerificationReason;
            if (state.DisplayStatus == "failed") return "文件与权限正常，实际显示检查失败";
            if (state.DisplayStatus == "passed") return "字体、权限和实际显示检查通过";
            if (state.DisplayStatus == "passed_with_warnings")
            {
                string text = "文件与权限正常，实绘存在局部差异";
                var report = Backend.Json<Report>(File.ReadAllText(state.DisplayReport, Encoding.UTF8));
                if (report.warnings != null && report.warnings.Length > 0)
                    text += "\n" + String.Join(" · ", report.warnings.Distinct().Take(3)).Replace("england", "英格兰")
                        .Replace("scotland", "苏格兰").Replace("wales", "威尔士");
                return text;
            }
            return state.InstallationMode == "Pinned" ? "原版字体文件与权限检查通过" : "文件与权限正常，等待实际显示检查";
        }
    }
}
