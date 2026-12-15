using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using AppleEmoji.UI;

namespace AppleEmoji
{
    internal sealed class FontState
    {
        public string Status { get; set; }
        public string Reason { get; set; }
        public string CurrentHash { get; set; }
        public string CurrentFont { get; set; }
        public string BackupPath { get; set; }
        public string DisplayStatus { get; set; }
        public string DisplayReport { get; set; }
        public string CoveragePath { get; set; }
        public string LogPath { get; set; }
        public string InstallationMode { get; set; }
        public string Warning { get; set; }
        public string VerificationReason { get; set; }
        public int Build { get; set; }
        public bool CanApply { get; set; }
        public bool CanRestore { get; set; }
        public bool CanCancel { get; set; }
        public bool BackupValid { get; set; }
        public bool VerificationPassed { get; set; }
        public bool NeedsConfirmation { get; set; }
        public bool UsePinnedApple { get; set; }
        public bool RestartRequired { get; set; }
        public bool Installed { get { return Status == "Installed"; } }
        public bool Original { get { return Status == "Original" || Status == "OriginalWithBackup"; } }
    }

    internal sealed class PanelState
    {
        public string message { get; set; }
        public string installedVersion { get; set; }
        public string runningVersion { get; set; }
        public bool installed { get; set; }
        public bool running { get; set; }
        public bool startupRegistered { get; set; }
        public bool ready { get; set; }
        public bool success { get; set; }
    }

    internal sealed class ProgressInfo
    {
        public int Percent { get; set; }
        public string Message { get; set; }
        public string Status { get; set; }
    }

    internal static class Backend
    {
        internal static readonly string Root = AppDomain.CurrentDomain.BaseDirectory;
        internal static readonly string PanelExe = Path.Combine(Root, "bin", "PanelController.exe");
        private static readonly string PowerShell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        private const string Script = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File AppleEmojiSwitcher.ps1 -Action ";

        internal static T Json<T>(string content)
        {
            return new JavaScriptSerializer { MaxJsonLength = 16 * 1024 * 1024 }.Deserialize<T>(content);
        }

        internal static ProcessStartInfo Info(string file, string args)
        {
            return new ProcessStartInfo(file, args) { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Root };
        }

        internal static async Task<string> Execute(string file, string args, Func<int, string, string> failure = null)
        {
            var info = Info(file, args);
            info.RedirectStandardOutput = info.RedirectStandardError = true;
            info.StandardOutputEncoding = info.StandardErrorEncoding = Encoding.UTF8;
            using (var process = Process.Start(info))
            {
                var stdout = process.StandardOutput.ReadToEndAsync();
                var stderr = process.StandardError.ReadToEndAsync();
                await Task.WhenAll(stdout, stderr, Task.Run(() => process.WaitForExit())).ConfigureAwait(false);
                if (process.ExitCode != 0)
                {
                    string error = String.IsNullOrWhiteSpace(stderr.Result) ? stdout.Result : stderr.Result;
                    if (failure != null) return failure(process.ExitCode, error);
                    throw new InvalidOperationException(error.Trim());
                }
                return stdout.Result;
            }
        }

        internal static async Task<FontState> Inspect()
        {
            string text = await Execute(PowerShell, Script + "Inspect").ConfigureAwait(false);
            var state = Json<FontState>(text);
            if (state == null || String.IsNullOrEmpty(state.Status)) throw new InvalidDataException("未收到有效的系统字体状态。");
            return state;
        }

        internal static async Task<PanelState> Panel(string command)
        {
            string text = await Execute(PanelExe, command + " --json", (code, output) => output).ConfigureAwait(false);
            var result = Json<PanelState>(text);
            if (result == null) throw new InvalidDataException("面板未返回状态。");
            if (!result.success) throw new InvalidOperationException(result.message);
            return result;
        }

        internal static ProgressInfo ReadProgress(string path)
        {
            using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (var reader = new StreamReader(stream, Encoding.UTF8))
                return Json<ProgressInfo>(reader.ReadToEnd());
        }

        internal static async Task<ProgressInfo> Run(string action, bool consent, IProgress<ProgressInfo> progress)
        {
            string id = Guid.NewGuid().ToString("N");
            string path = Path.Combine(Preferences.Root, "ui", "runs", id + ".json");
            var work = Execute(PowerShell, Script + action + " -RunId " + id + (consent ? " -AllowNoOriginalBackup" : ""),
                (code, error) =>
                {
                    if (!File.Exists(path)) throw new InvalidOperationException(error);
                    var result = ReadProgress(path);
                    if (result.Status != "failed" && result.Status != "cancelled" && code != 3010)
                        throw new InvalidOperationException(error);
                    return error;
                });
            DateTime last = DateTime.MinValue;
            while (!work.IsCompleted)
            {
                await Task.WhenAny(work, Task.Delay(200)).ConfigureAwait(false);
                var file = new FileInfo(path);
                if (!file.Exists || last == file.LastWriteTimeUtc) continue;
                last = file.LastWriteTimeUtc;
                progress.Report(ReadProgress(path));
            }
            await work.ConfigureAwait(false);
            if (!File.Exists(path)) throw new InvalidOperationException("未收到本次操作结果。");
            return ReadProgress(path);
        }
    }
}
