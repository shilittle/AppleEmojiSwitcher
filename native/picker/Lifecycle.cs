using Microsoft.Win32;
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading;

namespace AesPicker
{
    internal sealed class ControllerResult
    {
        internal bool Success;
        internal string Command;
        internal string State;
        internal string Message;
        internal string ManualAcceptance;
        internal bool Installed;
        internal bool Enabled;
        internal bool Running;
        internal bool Ready;
        internal string InstalledVersion;
        internal string RunningVersion;
        internal bool StartupRegistered;
        internal int InjectedCount;
        internal string FailureReason;

        internal static ControllerResult Create(bool success, string command, string state, string message, bool installed, bool enabled, string failureReason)
        {
            ControllerResult result = new ControllerResult();
            result.Success = success;
            result.Command = command;
            result.State = state;
            result.Message = message;
            result.ManualAcceptance = "pending";
            result.Installed = installed;
            result.Enabled = enabled;
            result.Running = false;
            result.Ready = false;
            result.StartupRegistered = enabled;
            result.InjectedCount = 0;
            result.FailureReason = failureReason ?? string.Empty;
            return result;
        }

        internal string ToJson()
        {
            return "{\"success\":" + JsonBoolean(Success)
                + ",\"command\":\"" + JsonString(Command) + "\""
                + ",\"state\":\"" + JsonString(State) + "\""
                + ",\"message\":\"" + JsonString(Message) + "\""
                + ",\"manualAcceptance\":\"" + JsonString(ManualAcceptance) + "\""
                + ",\"installed\":" + JsonBoolean(Installed)
                + ",\"enabled\":" + JsonBoolean(Enabled)
                + ",\"running\":" + JsonBoolean(Running)
                + ",\"ready\":" + JsonBoolean(Ready)
                + ",\"installedVersion\":\"" + JsonString(InstalledVersion) + "\""
                + ",\"runningVersion\":\"" + JsonString(RunningVersion) + "\""
                + ",\"startupRegistered\":" + JsonBoolean(StartupRegistered)
                + ",\"injectedCount\":0"
                + ",\"failureReason\":\"" + JsonString(FailureReason) + "\"}";
        }

        private static string JsonBoolean(bool value)
        {
            return value ? "true" : "false";
        }

        private static string JsonString(string value)
        {
            if (value == null)
            {
                return string.Empty;
            }

            StringBuilder builder = new StringBuilder(value.Length + 16);
            int i;
            for (i = 0; i < value.Length; i++)
            {
                char c = value[i];
                switch (c)
                {
                    case '\\': builder.Append("\\\\"); break;
                    case '\"': builder.Append("\\\""); break;
                    case '\b': builder.Append("\\b"); break;
                    case '\f': builder.Append("\\f"); break;
                    case '\n': builder.Append("\\n"); break;
                    case '\r': builder.Append("\\r"); break;
                    case '\t': builder.Append("\\t"); break;
                    default:
                        // Keep the machine protocol independent of the caller's
                        // OEM/ANSI/UTF-8 code page, including PowerShell redirects.
                        if (c < 0x20 || c > 0x7e)
                        {
                            builder.Append("\\u");
                            builder.Append(((int)c).ToString("x4", CultureInfo.InvariantCulture));
                        }
                        else
                        {
                            builder.Append(c);
                        }
                        break;
                }
            }
            return builder.ToString();
        }
    }

    internal sealed class LifecycleException : Exception
    {
        internal readonly string Reason;

        internal LifecycleException(string reason, string message)
            : base(message)
        {
            Reason = reason;
        }
    }

    internal sealed class PanelRuntime : IDisposable
    {
        internal readonly Mutex InstanceMutex;
        internal readonly EventWaitHandle StopEvent;
        internal readonly EventWaitHandle ReadyEvent;
        internal readonly EventWaitHandle ShowEvent;
        private readonly EventWaitHandle _legacyReadyEvent;
        private readonly RegisteredWaitHandle _publishLegacyReady;

        internal PanelRuntime(Mutex instanceMutex, EventWaitHandle stopEvent, EventWaitHandle readyEvent, EventWaitHandle showEvent, EventWaitHandle legacyReadyEvent)
        {
            InstanceMutex = instanceMutex;
            StopEvent = stopEvent;
            ReadyEvent = readyEvent;
            ShowEvent = showEvent;
            _legacyReadyEvent = legacyReadyEvent;
            _publishLegacyReady = ThreadPool.RegisterWaitForSingleObject(ReadyEvent, delegate
            {
                lock (_legacyReadyEvent)
                {
                    if (!_legacyReadyEvent.SafeWaitHandle.IsClosed) _legacyReadyEvent.Set();
                }
            }, null, Timeout.Infinite, true);
        }

        public void Dispose()
        {
            _publishLegacyReady.Unregister(null);
            lock (_legacyReadyEvent)
            {
                _legacyReadyEvent.Reset();
                _legacyReadyEvent.Close();
            }
            StopEvent.Close();
            ReadyEvent.Close();
            ShowEvent.Close();
            InstanceMutex.ReleaseMutex();
            InstanceMutex.Close();
        }
    }

    internal static class Lifecycle
    {
        private const string ProductDirectoryName = "AppleEmojiSwitcher";
        private const string PanelDirectoryName = "panel";
        private const string ControllerFileName = "PanelController.exe";
        private const string CatalogRelativePath = "picker-data\\catalog.tsv";
        private const string ImagesRelativePath = "picker-data\\images";
        private const string ManifestFileName = "install-manifest.txt";
        private const string RunValueName = "AppleEmojiSwitcher.PanelController";
        private const string AssetsResourceName = "AesPicker.Assets";
        private const string UninstallPendingPrefix = "# uninstall-pending:";
        private static readonly string[] OptionalMetadataFiles = new string[] {
            "picker-data\\LICENSE.txt", "picker-data\\NOTO-LICENSE.txt",
            "picker-data\\sources.json", "picker-data\\preview-report.json"
        };
        private const int StopWaitMilliseconds = 8000;
        private const int ReadyWaitMilliseconds = 8000;

        private sealed class PanelProcess
        {
            internal int Id;
            internal string Path;
            internal Version Version;
        }

        internal static ControllerResult Enable()
        {
            return InstallAndStart("enable");
        }

        internal static ControllerResult Upgrade()
        {
            return InstallAndStart("upgrade");
        }

        private static ControllerResult InstallAndStart(string command)
        {
            try
            {
                using (AcquireOperationLock())
                {
                    string installRoot = GetInstallRoot();
                    EnsureNoReparsePoints(installRoot);
                    ThrowIfUninstallPending(installRoot);
                    string controller = CombineUnder(installRoot, ControllerFileName);
                    bool enableStartup = command == "enable";

                    try
                    {
                        if (PathsEqual(GetExecutingControllerPath(), controller))
                        {
                            if (GetInstalledVersion() == null)
                            {
                                throw new LifecycleException("installed_payload_invalid", "已安装的面板文件不完整。");
                            }
                            EnsureSessionReady(controller, false);
                            if (enableStartup) SetStartupRegistration();
                        }
                        else
                        {
                            InstallPayload(installRoot, true, enableStartup);
                        }
                    }
                    catch (LifecycleException ex)
                    {
                        if (enableStartup && ex.Reason == "startup_not_ready") RemoveOwnedStartupRegistration();
                        throw;
                    }

                    return Result(true, command, enableStartup ? "enabled" : "upgraded", enableStartup
                        ? "面板增强已安装、启动并设置为登录时启动。"
                        : "面板已更新并在当前会话就绪。", string.Empty);
                }
            }
            catch (Exception ex)
            {
                return Failure(command, ex);
            }
        }

        internal static ControllerResult StartSession(string command)
        {
            try
            {
                using (AcquireOperationLock())
                {
                    ThrowIfUninstallPending(GetInstallRoot());
                    string controller = command == "start" && GetInstalledVersion() == GetExecutingVersion()
                        ? CombineUnder(GetInstallRoot(), ControllerFileName)
                        : GetExecutingControllerPath();
                    bool show = command == "show";
                    bool started = EnsureSessionReady(controller, show);
                    return Result(true, command, started ? "running" : (show ? "show_signaled" : "already_running"),
                        show ? "已请求显示当前会话的面板窗口。" : "面板已在当前会话就绪。", string.Empty);
                }
            }
            catch (Exception ex)
            {
                return Failure(command, ex);
            }
        }

        internal static ControllerResult Stop()
        {
            try
            {
                using (AcquireOperationLock())
                {
                    StopCurrentPanel();
                    return Result(true, "stop", "stopped", "当前会话的面板已停止。", string.Empty);
                }
            }
            catch (Exception ex)
            {
                return Failure("stop", ex);
            }
        }

        internal static ControllerResult Disable()
        {
            try
            {
                using (AcquireOperationLock())
                {
                    RemoveOwnedStartupRegistration();
                    StopCurrentPanel();
                    return Result(true, "disable", "disabled", "面板增强已停用，当前用户的登录启动项已移除。", string.Empty);
                }
            }
            catch (Exception ex)
            {
                return Failure("disable", ex);
            }
        }

        // Tray UI uses this for its login-start checkbox.  It deliberately
        // does not signal the session stop event: changing future-login state
        // must not close the panel that owns the checkbox.
        internal static ControllerResult ConfigureStartup(bool enabled)
        {
            try
            {
                using (AcquireOperationLock())
                {
                    string installRoot = GetInstallRoot();
                    EnsureNoReparsePoints(installRoot);
                    ThrowIfUninstallPending(installRoot);

                    if (!enabled)
                    {
                        RemoveOwnedStartupRegistration();
                        return Result(true, "configure_startup", "startup_disabled", "登录启动项已移除。", string.Empty);
                    }

                    if (GetInstalledVersion() == null)
                    {
                        if (File.Exists(CombineUnder(installRoot, ControllerFileName)) || File.Exists(CombineUnder(installRoot, ManifestFileName)))
                        {
                            EnsureInstalledControllerCanBeUpdated(installRoot);
                            throw new LifecycleException("installed_payload_invalid", "现有面板安装不完整，请先升级面板。");
                        }
                        // A portable copy needs a stable location for future logins.
                        InstallPayload(installRoot, false, true);
                    }
                    else
                    {
                        SetStartupRegistration();
                    }

                    return Result(true, "configure_startup", "startup_enabled", "已设置登录启动项。", string.Empty);
                }
            }
            catch (Exception ex)
            {
                return Failure("configure_startup", ex);
            }
        }

        internal static ControllerResult Status()
        {
            try
            {
                ControllerResult result = Result(true, "status", string.Empty, string.Empty, string.Empty);
                bool uninstallPending = HasAnyUninstallPending(GetInstallRoot());
                string state;
                string message;
                if (uninstallPending)
                {
                    state = "uninstall_pending";
                    message = "卸载清理仍在等待或需要重试；在此之前不会启动面板。";
                }
                else if (result.Running)
                {
                    state = result.Ready ? "running" : "starting";
                    message = result.Ready
                        ? "面板正在当前会话运行。"
                        : "面板进程已获得会话锁，但尚未报告就绪。";
                }
                else if (!result.Installed)
                {
                    state = "uninstalled";
                    message = "面板增强尚未安装。";
                }
                else if (!result.Enabled)
                {
                    state = "disabled";
                    message = "面板增强已安装但未启用。";
                }
                else
                {
                    state = "enabled";
                    message = "面板增强已启用，将在当前用户下次登录时启动。";
                }
                result.State = state;
                result.Message = message;
                return result;
            }
            catch (Exception ex)
            {
                return Failure("status", ex);
            }
        }

        internal static ControllerResult Uninstall()
        {
            try
            {
                using (AcquireOperationLock())
                {
                    ControllerResult disabled = Disable();
                    if (!disabled.Success)
                    {
                        return Result(false, "uninstall", "failed", "面板后台尚未停止，未删除安装文件。", disabled.FailureReason);
                    }

                    string installRoot = GetInstallRoot();
                    string manifestPath = CombineUnder(installRoot, ManifestFileName);
                    if (!File.Exists(manifestPath))
                    {
                        if (!File.Exists(CombineUnder(installRoot, ControllerFileName)))
                        {
                            return ControllerResult.Create(true, "uninstall", "uninstalled", "面板增强已卸载。", false, false, string.Empty);
                        }
                        return Result(false, "uninstall", "failed", "找不到安装清单，为保护非本工具文件未执行删除。", "manifest_missing");
                    }

                    List<string> files = ReadManifest(installRoot);
                    files.Add(ManifestFileName);
                    string currentController = GetExecutingControllerPath();
                    string installedController = CombineUnder(installRoot, ControllerFileName);
                    if (PathsEqual(currentController, installedController))
                    {
                        ScheduleSelfCleanup(installRoot);
                        return ControllerResult.Create(true, "uninstall", "uninstall_scheduled", "面板增强已停用，安装文件将在控制器退出后清理。", true, false, string.Empty);
                    }

                    DeleteManifestOwnedFiles(installRoot, files);
                    return ControllerResult.Create(true, "uninstall", "uninstalled", "面板增强已卸载；未列入清单的用户数据已保留。", false, false, string.Empty);
                }
            }
            catch (Exception ex)
            {
                return Failure("uninstall", ex);
            }
        }

        private static Version GetInstalledVersion()
        {
            string root = GetInstallRoot();
            string controller = CombineUnder(root, ControllerFileName);
            if (!File.Exists(controller)) return null;
            EnsureNoReparsePoints(controller);
            Version version;
            bool embedded;
            try { version = InspectInstalledController(controller, out embedded); }
            catch (BadImageFormatException) { return null; }
            catch (FileNotFoundException) { return null; }
            if (version == null) return null;

            if (embedded)
            {
                return ReadManifestIfPresent(root).Contains(ControllerFileName, StringComparer.OrdinalIgnoreCase) ? version : null;
            }
            string catalog = CombineUnder(root, CatalogRelativePath);
            EnsureNoReparsePoints(catalog);
            return File.Exists(catalog) ? version : null;
        }

        internal static bool IsEnabled()
        {
            try
            {
                RegistryKey key = Registry.CurrentUser.OpenSubKey(GetRunRegistryPath(), false);
                if (key == null)
                {
                    return false;
                }
                using (key)
                {
                    object value = key.GetValue(RunValueName, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
                    string text = value as string;
                    return string.Equals(text, GetStartupCommand(), StringComparison.OrdinalIgnoreCase);
                }
            }
            catch
            {
                return false;
            }
        }

        internal static ControllerResult CleanupAfterParentExit(int parentProcessId, string token)
        {
            try
            {
                if (parentProcessId <= 0 || string.IsNullOrEmpty(token) || token.Length != 32)
                {
                    return Result(false, "cleanup", "failed", "内部清理参数无效。", "invalid_cleanup_request");
                }
                WaitForParentExit(parentProcessId);
                using (AcquireOperationLock())
                {
                    string installRoot = GetInstallRoot();
                    if (!HasUninstallPendingToken(installRoot, token))
                    {
                        return Result(false, "cleanup", "failed", "卸载清理标记不匹配，未删除文件。", "cleanup_token_mismatch");
                    }
                    List<string> files = ReadManifest(installRoot);
                    files.Add(ManifestFileName);
                    DeleteManifestOwnedFiles(installRoot, files);
                    return ControllerResult.Create(true, "cleanup", "uninstalled", "面板安装文件已清理。", false, false, string.Empty);
                }
            }
            catch (Exception ex)
            {
                try { RecordUninstallFailure(ex); } catch { }
                return Failure("cleanup", ex);
            }
        }

        internal static string GetInstalledDataRootOrCurrent()
        {
            string current = CombineUnder(GetApplicationBaseDirectory(), "picker-data");
            if (HasEmbeddedAssets() || File.Exists(CombineUnder(current, "catalog.tsv")))
            {
                return current;
            }
            string installed = GetInstallRoot();
            if (GetInstalledVersion() == GetExecutingVersion())
            {
                return CombineUnder(installed, "picker-data");
            }
            return CombineUnder(GetApplicationBaseDirectory(), "picker-data");
        }

        internal static PanelRuntime TryAcquireRuntime(bool managedLaunch)
        {
            using (IDisposable operation = managedLaunch ? null : AcquireOperationLock())
            {
                ThrowIfUninstallPending(GetInstallRoot());
                return TryAcquireRuntime();
            }
        }

        private static PanelRuntime TryAcquireRuntime()
        {
            string mutexName = GetObjectName("instance");
            Mutex mutex = new Mutex(false, mutexName);
            bool acquired = false;
            EventWaitHandle stop = null;
            EventWaitHandle ready = null;
            EventWaitHandle show = null;
            EventWaitHandle legacyReady = null;
            try
            {
                try { acquired = mutex.WaitOne(0); }
                catch (AbandonedMutexException) { acquired = true; }
                if (!acquired)
                {
                    mutex.Close();
                    return null;
                }
                stop = new EventWaitHandle(false, EventResetMode.ManualReset, GetObjectName("stop"));
                ready = new EventWaitHandle(false, EventResetMode.ManualReset, GetReadyEventName(GetCurrentProcessId(), GetExecutingVersion()));
                show = new EventWaitHandle(false, EventResetMode.AutoReset, GetObjectName("show"));
                legacyReady = new EventWaitHandle(false, EventResetMode.ManualReset, GetObjectName("ready"));
                stop.Reset();
                ready.Reset();
                show.Reset();
                legacyReady.Reset();
                return new PanelRuntime(mutex, stop, ready, show, legacyReady);
            }
            catch
            {
                if (stop != null) stop.Close();
                if (ready != null) ready.Close();
                if (show != null) show.Close();
                if (legacyReady != null) legacyReady.Close();
                if (acquired) mutex.ReleaseMutex();
                mutex.Close();
                throw;
            }
        }

        internal static void HideConsoleWindow()
        {
            IntPtr console = LifecycleNativeMethods.GetConsoleWindow();
            if (console != IntPtr.Zero)
            {
                LifecycleNativeMethods.ShowWindow(console, 0);
            }
        }

        internal static void WriteStartupFailureLog(Exception exception)
        {
            try
            {
                string root = GetInstallRoot();
                string userData = CombineUnder(root, "user-data");
                EnsureDirectorySafe(userData);
                string log = CombineUnder(userData, "startup-errors.log");
                if (File.Exists(log) && (File.GetAttributes(log) & FileAttributes.ReparsePoint) != 0)
                {
                    return;
                }
                string line = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture) + " " + GetFailureReason(exception) + " " + exception.Message + Environment.NewLine;
                File.AppendAllText(log, line, new UTF8Encoding(false));
            }
            catch
            {
                // A background process must not turn a diagnostic write failure
                // into a second startup failure or touch an arbitrary location.
            }
        }

        // The UI opens this current-user/current-session AutoReset event and
        // consumes it on its UI thread.  The method returns null only when the
        // run process disappeared before the UI was initialized.
        internal static EventWaitHandle TryOpenShowEvent()
        {
            try
            {
                return EventWaitHandle.OpenExisting(GetObjectName("show"));
            }
            catch (WaitHandleCannotBeOpenedException)
            {
                return null;
            }
        }

        internal static void ShowExistingPanel()
        {
            PanelProcess running = GetRunningPanel();
            if (running == null)
            {
                throw new LifecycleException("show_target_exited", "面板实例已退出。");
            }
            WaitForExistingPanel(running, GetExecutingVersion(), true);
        }

        [DllImport("user32.dll")]
        private static extern bool AllowSetForegroundWindow(int processId);

        private static bool SignalShow(int processId)
        {
            try
            {
                using (EventWaitHandle show = EventWaitHandle.OpenExisting(GetObjectName("show")))
                {
                    if (GetPanelProcessId() != processId) return false;
                    AllowSetForegroundWindow(processId);
                    return show.Set();
                }
            }
            catch (WaitHandleCannotBeOpenedException)
            {
                return false;
            }
        }

        internal static string GetFailureReason(Exception ex)
        {
            LifecycleException lifecycle = ex as LifecycleException;
            if (lifecycle != null)
            {
                return lifecycle.Reason;
            }
            if (ex is UnauthorizedAccessException)
            {
                return "access_denied";
            }
            if (ex is IOException)
            {
                return "io_failure";
            }
            return "unexpected_error";
        }

        private static int GetWaitMilliseconds(int productionDefault)
        {
            if (!IsLifecycleTestMode())
            {
                return productionDefault;
            }
            int configured;
            string raw = Environment.GetEnvironmentVariable("AES_PICKER_TEST_WAIT_MS");
            if (int.TryParse(raw, NumberStyles.Integer, CultureInfo.InvariantCulture, out configured) && configured >= 250 && configured <= productionDefault)
            {
                return configured;
            }
            return productionDefault;
        }

        private static ControllerResult Result(bool success, string command, string state, string message, string reason)
        {
            Version installed = GetInstalledVersion();
            PanelProcess running = GetRunningPanel();
            ControllerResult result = ControllerResult.Create(success, command, state, message, installed != null, IsEnabled(), reason);
            result.InstalledVersion = FormatVersion(installed);
            result.Running = running != null;
            if (running != null)
            {
                result.RunningVersion = FormatVersion(running.Version);
                result.Ready = IsPanelReady(running.Id, running.Version);
            }
            return result;
        }

        internal static ControllerResult Failure(string command, Exception exception)
        {
            string reason = GetFailureReason(exception);
            string message = exception.Message;
            try { return Result(false, command, "failed", message, reason); }
            catch (Exception)
            {
                return ControllerResult.Create(false, command, "failed", message, false, false, reason);
            }
        }

        private static string FormatVersion(Version version)
        {
            if (version == null) return string.Empty;
            return version.ToString(version.Revision > 0 ? 4 : 3);
        }

        private static Version GetExecutingVersion()
        {
            return Assembly.GetExecutingAssembly().GetName().Version;
        }

        private static string GetApplicationBaseDirectory()
        {
            return Path.GetFullPath(AppDomain.CurrentDomain.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
        }

        private static string GetLocalAppData()
        {
            string root = Environment.GetEnvironmentVariable("LOCALAPPDATA");
            if (string.IsNullOrEmpty(root))
            {
                root = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            }
            if (string.IsNullOrEmpty(root))
            {
                throw new LifecycleException("localappdata_unavailable", "无法确定 LOCALAPPDATA。 ");
            }
            return Path.GetFullPath(root.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
        }

        private static string GetManagedBaseRoot()
        {
            return CombineUnder(GetLocalAppData(), ProductDirectoryName);
        }

        private static string GetInstallRoot()
        {
            return CombineUnder(GetManagedBaseRoot(), PanelDirectoryName);
        }

        private static string GetRunRegistryPath()
        {
            if (IsLifecycleTestMode())
            {
                string testPath = Environment.GetEnvironmentVariable("AES_PICKER_TEST_REGISTRY_PATH");
                if (string.IsNullOrEmpty(testPath))
                {
                    testPath = "Software\\AppleEmojiSwitcher\\Tests\\PanelController";
                }
                if (!testPath.StartsWith("Software\\AppleEmojiSwitcher\\Tests\\", StringComparison.OrdinalIgnoreCase))
                {
                    throw new LifecycleException("invalid_test_registry_path", "测试注册表路径必须位于 AppleEmojiSwitcher\\Tests。 ");
                }
                return testPath;
            }
            return "Software\\Microsoft\\Windows\\CurrentVersion\\Run";
        }

        private static bool IsLifecycleTestMode()
        {
            return string.Equals(Environment.GetEnvironmentVariable("AES_PICKER_TEST_MODE"), "1", StringComparison.Ordinal);
        }

        private static string GetStartupCommand()
        {
            return QuoteForCommandLine(CombineUnder(GetInstallRoot(), ControllerFileName)) + " run --background";
        }

        private static void SetStartupRegistration()
        {
            RegistryKey key = Registry.CurrentUser.CreateSubKey(GetRunRegistryPath());
            if (key == null)
            {
                throw new LifecycleException("registry_unavailable", "无法创建当前用户的登录启动项。 ");
            }
            using (key)
            {
                key.SetValue(RunValueName, GetStartupCommand(), RegistryValueKind.String);
            }
        }

        private static void RemoveOwnedStartupRegistration()
        {
            RegistryKey key = Registry.CurrentUser.OpenSubKey(GetRunRegistryPath(), true);
            if (key == null)
            {
                return;
            }
            using (key)
            {
                object value = key.GetValue(RunValueName, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
                string text = value as string;
                if (string.Equals(text, GetStartupCommand(), StringComparison.OrdinalIgnoreCase))
                {
                    key.DeleteValue(RunValueName, false);
                }
            }
        }

        private static string QuoteForCommandLine(string path)
        {
            return "\"" + path.Replace("\"", "\\\"") + "\"";
        }

        private static List<string> GetSourcePayload(string sourceRoot)
        {
            EnsureNoReparsePoints(sourceRoot);
            string catalog = CombineUnder(sourceRoot, CatalogRelativePath);
            string images = CombineUnder(sourceRoot, ImagesRelativePath);

            if (HasEmbeddedAssets())
            {
                return new List<string>(new string[] { ControllerFileName });
            }

            if (!File.Exists(catalog))
            {
                throw new LifecycleException("source_catalog_missing", "便携包缺少 picker-data\\catalog.tsv。 ");
            }
            if (!Directory.Exists(images))
            {
                throw new LifecycleException("source_images_missing", "便携包缺少 picker-data\\images 目录。 ");
            }

            List<string> result = new List<string>();
            result.Add(ControllerFileName);
            result.Add(CatalogRelativePath);
            AddOptionalMetadataFiles(sourceRoot, result);
            AddImageFiles(sourceRoot, images, result);
            return result;
        }

        private static void AddOptionalMetadataFiles(string sourceRoot, List<string> files)
        {
            int i;
            for (i = 0; i < OptionalMetadataFiles.Length; i++)
            {
                string relative = OptionalMetadataFiles[i];
                string file = CombineUnder(sourceRoot, relative);
                if (!File.Exists(file))
                {
                    continue;
                }
                if ((File.GetAttributes(file) & FileAttributes.ReparsePoint) != 0)
                {
                    throw new LifecycleException("unsafe_reparse_path", "拒绝复制重解析点元数据文件。 ");
                }
                files.Add(relative);
            }
        }

        private static void AddImageFiles(string sourceRoot, string directory, List<string> files)
        {
            EnsureNoReparsePoints(directory);
            string[] names = Directory.GetFiles(directory);
            int i;
            for (i = 0; i < names.Length; i++)
            {
                FileInfo info = new FileInfo(names[i]);
                if ((info.Attributes & FileAttributes.ReparsePoint) != 0)
                {
                    throw new LifecycleException("unsafe_reparse_path", "拒绝复制重解析点文件。 ");
                }
                string relative = MakeRelativePath(sourceRoot, info.FullName);
                if (!IsManifestEntryAllowed(relative))
                {
                    throw new LifecycleException("invalid_source_file", "数据目录含有不允许的文件路径。 ");
                }
                files.Add(relative);
            }

            string[] children = Directory.GetDirectories(directory);
            for (i = 0; i < children.Length; i++)
            {
                DirectoryInfo child = new DirectoryInfo(children[i]);
                if ((child.Attributes & FileAttributes.ReparsePoint) != 0)
                {
                    throw new LifecycleException("unsafe_reparse_path", "拒绝复制重解析点目录。 ");
                }
                AddImageFiles(sourceRoot, child.FullName, files);
            }
        }

        private static void InstallPayload(string installRoot, bool start, bool enableStartup)
        {
            string sourceController = GetExecutingControllerPath();
            string sourceRoot = Path.GetDirectoryName(sourceController);
            List<string> sourceFiles = GetSourcePayload(sourceRoot);
            List<string> previousFiles = ReadManifestIfPresent(installRoot);
            string baseRoot = GetManagedBaseRoot();
            EnsureDirectorySafe(baseRoot);
            string staging = CombineUnder(baseRoot, "panel.staging-" + Guid.NewGuid().ToString("N"));
            string incoming = CombineUnder(staging, "incoming");
            string originals = CombineUnder(staging, "originals");
            List<string> changedFiles = new List<string>();
            PanelProcess previousPanel = null;
            bool previousStopped = false;
            bool retainOriginals = false;
            Process candidate = null;
            try
            {
                foreach (string relative in sourceFiles)
                {
                    string source = relative == ControllerFileName ? sourceController : CombineUnder(sourceRoot, relative);
                    CopyFileSafe(source, CombineUnder(incoming, relative));
                }
                WriteManifest(incoming, sourceFiles);

                if (start)
                {
                    previousPanel = GetRunningPanel();
                    StopCurrentPanel(previousPanel == null ? 0 : previousPanel.Id);
                    previousStopped = previousPanel != null;
                }
                EnsureInstalledControllerCanBeUpdated(installRoot);

                foreach (string relative in sourceFiles)
                {
                    ReplacePayloadFile(installRoot, incoming, originals, relative, changedFiles);
                }
                if (start)
                {
                    string controller = CombineUnder(installRoot, ControllerFileName);
                    candidate = LaunchPanel(controller, GetExecutingVersion(), false);
                    WaitForPanelReady(candidate, GetExecutingVersion());
                }

                // Legacy assets remain at their original paths until the installed
                // candidate owns the session and has reported UI readiness.
                foreach (string relative in previousFiles.Except(sourceFiles, StringComparer.OrdinalIgnoreCase))
                {
                    string target = CombineUnder(installRoot, relative);
                    EnsureNoReparsePoints(target);
                    if (File.Exists(target))
                    {
                        string original = CombineUnder(originals, relative);
                        EnsureDirectorySafe(Path.GetDirectoryName(original));
                        File.Move(target, original);
                        changedFiles.Add(relative);
                    }
                }
                ReplacePayloadFile(installRoot, incoming, originals, ManifestFileName, changedFiles);
                if (candidate != null && (candidate.HasExited || !IsPanelReady(candidate.Id, GetExecutingVersion())))
                {
                    throw new LifecycleException("startup_not_ready", "新版面板在升级提交前已退出或失去就绪状态。");
                }
                if (enableStartup) SetStartupRegistration();
            }
            catch (Exception failure)
            {
                try
                {
                    if (candidate != null) StopLaunchedPanel(candidate);
                    RestorePayload(installRoot, originals, changedFiles);
                    if (previousStopped)
                    {
                        using (Process process = LaunchPanel(previousPanel.Path, previousPanel.Version, false))
                        {
                            WaitForPanelReady(process, previousPanel.Version);
                        }
                    }
                }
                catch (Exception rollback)
                {
                    retainOriginals = changedFiles.Any(relative => File.Exists(CombineUnder(originals, relative)));
                    throw new LifecycleException("upgrade_rollback_failed", failure.Message + " 恢复面板失败：" + rollback.Message
                        + (retainOriginals ? " 原文件位于 " + originals + "。" : string.Empty));
                }
                throw;
            }
            finally
            {
                if (candidate != null) candidate.Dispose();
                if (!retainOriginals) DeleteStagingDirectory(staging);
            }
        }

        private static void ReplacePayloadFile(string installRoot, string incoming, string originals, string relative, List<string> changedFiles)
        {
            string target = CombineUnder(installRoot, relative);
            string source = CombineUnder(incoming, relative);
            EnsureNoReparsePoints(target);
            if (File.Exists(target))
            {
                string original = CombineUnder(originals, relative);
                EnsureDirectorySafe(Path.GetDirectoryName(original));
                try
                {
                    File.Replace(source, target, original);
                }
                finally
                {
                    if (File.Exists(original)) changedFiles.Add(relative);
                }
            }
            else
            {
                EnsureDirectorySafe(Path.GetDirectoryName(target));
                File.Move(source, target);
                changedFiles.Add(relative);
            }
        }

        private static void RestorePayload(string installRoot, string originals, List<string> changedFiles)
        {
            for (int i = changedFiles.Count - 1; i >= 0; i--)
            {
                string target = CombineUnder(installRoot, changedFiles[i]);
                string original = CombineUnder(originals, changedFiles[i]);
                EnsureNoReparsePoints(target);
                if (!File.Exists(original)) File.Delete(target);
                else if (File.Exists(target)) File.Replace(original, target, null);
                else File.Move(original, target);
            }
        }

        private static void EnsureInstalledControllerCanBeUpdated(string installRoot)
        {
            string controller = CombineUnder(installRoot, ControllerFileName);
            if (!File.Exists(controller))
            {
                return;
            }
            if ((File.GetAttributes(controller) & FileAttributes.ReparsePoint) != 0)
            {
                throw new LifecycleException("unsafe_reparse_path", "拒绝覆盖重解析点控制器文件。 ");
            }
            try
            {
                using (FileStream stream = new FileStream(controller, FileMode.Open, FileAccess.ReadWrite, FileShare.None)) { }
            }
            catch (IOException)
            {
                throw new LifecycleException("installed_controller_locked", "已安装的面板控制器正在其他会话使用，未覆盖文件。 ");
            }
        }

        private static string GetExecutingControllerPath()
        {
            string path = Assembly.GetExecutingAssembly().Location;
            if (!File.Exists(path))
            {
                throw new LifecycleException("source_controller_missing", "无法定位正在运行的 PanelController.exe。 ");
            }
            path = Path.GetFullPath(path);
            EnsureNoReparsePoints(path);
            return path;
        }

        private static bool HasEmbeddedAssets()
        {
            return Assembly.GetExecutingAssembly().GetManifestResourceInfo(AssetsResourceName) != null;
        }

        private static Version InspectInstalledController(string controller, out bool embedded)
        {
            byte[] image = File.ReadAllBytes(controller);
            AppDomain inspectionDomain = AppDomain.CreateDomain("AppleEmojiSwitcher.PanelMetadata");
            try
            {
                string inspectorAssembly = Assembly.GetExecutingAssembly().Location;
                EmbeddedControllerInspector inspector = (EmbeddedControllerInspector)inspectionDomain.CreateInstanceFromAndUnwrap(inspectorAssembly, typeof(EmbeddedControllerInspector).FullName);
                return inspector.ReadPanelVersion(image, AssetsResourceName, out embedded);
            }
            finally
            {
                AppDomain.Unload(inspectionDomain);
            }
        }

        private static void CopyFileSafe(string source, string destination)
        {
            EnsureNoReparsePoints(source);
            string parent = Path.GetDirectoryName(destination);
            EnsureDirectorySafe(parent);
            if (File.Exists(destination) && (File.GetAttributes(destination) & FileAttributes.ReparsePoint) != 0)
            {
                throw new LifecycleException("unsafe_reparse_path", "拒绝覆盖重解析点文件。 ");
            }
            File.Copy(source, destination, true);
        }

        private static List<string> ReadManifestIfPresent(string installRoot)
        {
            string manifest = CombineUnder(installRoot, ManifestFileName);
            if (!File.Exists(manifest))
            {
                return new List<string>();
            }
            return ReadManifest(installRoot);
        }

        private static List<string> ReadManifest(string installRoot)
        {
            string manifest = CombineUnder(installRoot, ManifestFileName);
            EnsureNoReparsePoints(manifest);
            string[] lines = File.ReadAllLines(manifest, new UTF8Encoding(false));
            List<string> result = new List<string>();
            int i;
            for (i = 0; i < lines.Length; i++)
            {
                string entry = lines[i].Trim().Replace('/', '\\');
                if (entry.Length == 0 || entry.StartsWith("#", StringComparison.Ordinal))
                {
                    continue;
                }
                if (!IsManifestEntryAllowed(entry))
                {
                    throw new LifecycleException("invalid_manifest", "安装清单含有不允许的路径，已停止清理。 ");
                }
                if (!result.Contains(entry, StringComparer.OrdinalIgnoreCase))
                {
                    result.Add(entry);
                }
            }
            return result;
        }

        private static void WriteManifest(string installRoot, IList<string> files)
        {
            string manifest = CombineUnder(installRoot, ManifestFileName);
            if (File.Exists(manifest) && (File.GetAttributes(manifest) & FileAttributes.ReparsePoint) != 0)
            {
                throw new LifecycleException("unsafe_reparse_path", "拒绝覆盖重解析点安装清单。 ");
            }
            StringBuilder contents = new StringBuilder();
            contents.AppendLine("# AppleEmojiSwitcher PanelController manifest v1");
            int i;
            for (i = 0; i < files.Count; i++)
            {
                if (!IsManifestEntryAllowed(files[i]))
                {
                    throw new LifecycleException("invalid_manifest", "安装清单含有不允许的路径。 ");
                }
                contents.AppendLine(files[i]);
            }
            File.WriteAllText(manifest, contents.ToString(), new UTF8Encoding(false));
        }

        private static void DeleteManifestOwnedFiles(string installRoot, IList<string> files)
        {
            int i;
            for (i = 0; i < files.Count; i++)
            {
                DeleteOneManifestOwnedFile(installRoot, files[i]);
            }
            TryRemoveEmptyDirectories(installRoot);
        }

        private static void DeleteOneManifestOwnedFile(string installRoot, string relative)
        {
            if (!IsManifestEntryAllowed(relative) && !string.Equals(relative, ManifestFileName, StringComparison.OrdinalIgnoreCase))
            {
                throw new LifecycleException("invalid_manifest", "拒绝删除未清单允许的路径。 ");
            }
            string file = CombineUnder(installRoot, relative);
            if (!File.Exists(file))
            {
                return;
            }
            if ((File.GetAttributes(file) & FileAttributes.ReparsePoint) != 0)
            {
                throw new LifecycleException("unsafe_reparse_path", "拒绝删除重解析点文件。 ");
            }
            File.Delete(file);
        }

        private static void TryRemoveEmptyDirectories(string installRoot)
        {
            string images = CombineUnder(installRoot, ImagesRelativePath);
            string data = CombineUnder(installRoot, "picker-data");
            TryRemoveEmptyDirectory(images);
            TryRemoveEmptyDirectory(data);
            TryRemoveEmptyDirectory(installRoot);
        }

        private static void TryRemoveEmptyDirectory(string path)
        {
            if (!Directory.Exists(path))
            {
                return;
            }
            if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            {
                throw new LifecycleException("unsafe_reparse_path", "拒绝删除重解析点目录。 ");
            }
            if (Directory.GetFileSystemEntries(path).Length == 0)
            {
                Directory.Delete(path, false);
            }
        }

        private static bool EnsureSessionReady(string controller, bool show)
        {
            Version version = GetExecutingVersion();
            PanelProcess running = GetRunningPanel();
            if (running != null)
            {
                WaitForExistingPanel(running, version, show);
                return false;
            }

            using (Process process = LaunchPanel(controller, version, show))
            {
                try { WaitForPanelReady(process, version); }
                catch
                {
                    StopLaunchedPanel(process);
                    throw;
                }
            }
            return true;
        }

        private static void WaitForExistingPanel(PanelProcess running, Version expectedVersion, bool show)
        {
            CheckRunningVersion(running.Version, expectedVersion);
            using (Process process = Process.GetProcessById(running.Id))
            {
                WaitForPanelReady(process, expectedVersion);
            }
            if (show && !SignalShow(running.Id))
            {
                throw new LifecycleException("show_target_exited", "面板实例已退出。");
            }
        }

        private static void CheckRunningVersion(Version actualVersion, Version expectedVersion)
        {
            if (actualVersion != expectedVersion)
            {
                throw new LifecycleException("running_version_mismatch", "当前会话运行的面板版本是 " + FormatVersion(actualVersion)
                    + "，请求使用版本 " + FormatVersion(expectedVersion) + "。");
            }
        }

        private static Process LaunchPanel(string controller, Version version, bool show)
        {
            ProcessStartInfo info = new ProcessStartInfo();
            info.FileName = controller;
            info.Arguments = show ? "show --background" : "run --background";
            if (UsesProcessReadyEvent(version)) info.Arguments += " --managed-launch";
            info.WorkingDirectory = Path.GetDirectoryName(controller);
            // The long-lived UI must not inherit the caller's JSON output pipes.
            info.UseShellExecute = true;
            info.WindowStyle = ProcessWindowStyle.Hidden;
            Process process = Process.Start(info);
            if (process == null) throw new LifecycleException("startup_failed", "无法启动面板进程。");
            return process;
        }

        private static void WaitForPanelReady(Process process, Version expectedVersion)
        {
            Stopwatch watch = Stopwatch.StartNew();
            int timeout = GetWaitMilliseconds(ReadyWaitMilliseconds);
            int processId = process.Id;
            while (!process.HasExited)
            {
                if (IsPanelReady(processId, expectedVersion))
                {
                    PanelProcess ready = ReadPanelProcess(process);
                    if (ready == null) break;
                    CheckRunningVersion(ready.Version, expectedVersion);
                    if (GetPanelProcessId() == processId) return;
                }
                if (watch.ElapsedMilliseconds >= timeout) break;
                Thread.Sleep(35);
            }
            throw new LifecycleException("startup_not_ready", "面板进程未报告就绪。");
        }

        private static void StopCurrentPanel()
        {
            StopCurrentPanel(GetPanelProcessId());
        }

        private static void StopCurrentPanel(int processId)
        {
            if (processId != 0)
            {
                Process process;
                try { process = Process.GetProcessById(processId); }
                catch (ArgumentException) { process = null; }
                if (process != null)
                {
                    using (process)
                    {
                        if (!TryStopProcess(process))
                        {
                            throw new LifecycleException("stop_timeout", "当前会话的面板未在限定时间内退出。");
                        }
                    }
                }
            }
            if (GetPanelProcessId() != 0)
            {
                throw new LifecycleException("stop_timeout", "当前会话仍有面板进程运行。");
            }
        }

        private static void StopLaunchedPanel(Process process)
        {
            if (TryStopProcess(process)) return;
            try { process.Kill(); }
            catch (InvalidOperationException) { if (!process.HasExited) throw; }
            if (!process.WaitForExit(GetWaitMilliseconds(StopWaitMilliseconds)))
            {
                throw new LifecycleException("stop_timeout", "本次启动的面板进程未退出。");
            }
        }

        private static bool TryStopProcess(Process process)
        {
            int timeout = GetWaitMilliseconds(StopWaitMilliseconds);
            Stopwatch watch = Stopwatch.StartNew();
            while (!process.HasExited)
            {
                if (TrySignalStop(process.Id))
                {
                    return process.WaitForExit(Math.Max(0, timeout - (int)watch.ElapsedMilliseconds));
                }
                if (watch.ElapsedMilliseconds >= timeout) break;
                Thread.Sleep(35);
            }
            return process.HasExited;
        }

        private static bool TrySignalStop(int processId)
        {
            try
            {
                using (EventWaitHandle stop = EventWaitHandle.OpenExisting(GetObjectName("stop")))
                {
                    return GetPanelProcessId() == processId && stop.Set();
                }
            }
            catch (WaitHandleCannotBeOpenedException)
            {
                return false;
            }
        }

        private static int GetPanelProcessId()
        {
            try
            {
                using (Mutex mutex = Mutex.OpenExisting(GetObjectName("instance")))
                {
                    // All released controllers use this mutex. Its owner identifies
                    // the panel even while another controller command is running.
                    LifecycleNativeMethods.MutexOwner owner;
                    int status = LifecycleNativeMethods.NtQueryMutant(mutex.SafeWaitHandle, LifecycleNativeMethods.MutantOwnerInformation,
                        out owner, IntPtr.Size * 2, IntPtr.Zero);
                    if (status < 0)
                    {
                        throw new LifecycleException("runtime_query_failed", "无法查询面板会话锁持有者，NTSTATUS 0x"
                            + status.ToString("X8", CultureInfo.InvariantCulture) + "。");
                    }
                    return owner.ProcessId.ToInt32();
                }
            }
            catch (WaitHandleCannotBeOpenedException)
            {
                return 0;
            }
        }

        private static PanelProcess GetRunningPanel()
        {
            int processId = GetPanelProcessId();
            if (processId == 0) return null;
            Process process;
            try { process = Process.GetProcessById(processId); }
            catch (ArgumentException) { return null; }
            using (process) { return ReadPanelProcess(process); }
        }

        private static PanelProcess ReadPanelProcess(Process process)
        {
            if (process.HasExited) return null;
            string path;
            try
            {
                path = process.MainModule.FileName;
            }
            catch (System.ComponentModel.Win32Exception)
            {
                if (process.HasExited) return null;
                throw;
            }
            return new PanelProcess { Id = process.Id, Path = path, Version = AssemblyName.GetAssemblyName(path).Version };
        }

        private static bool IsPanelReady(int processId, Version version)
        {
            try
            {
                using (EventWaitHandle ready = EventWaitHandle.OpenExisting(GetReadyEventName(processId, version)))
                {
                    return ready.WaitOne(0) && GetPanelProcessId() == processId;
                }
            }
            catch (WaitHandleCannotBeOpenedException)
            {
                return false;
            }
        }

        private static bool UsesProcessReadyEvent(Version version)
        {
            return version.Major >= 2;
        }

        private static string GetReadyEventName(int processId, Version version)
        {
            return GetObjectName(UsesProcessReadyEvent(version) ? "ready." + processId.ToString(CultureInfo.InvariantCulture) : "ready");
        }

        private static int GetCurrentProcessId()
        {
            using (Process process = Process.GetCurrentProcess()) { return process.Id; }
        }

        private static string GetObjectName(string item)
        {
            string sid;
            try
            {
                using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
                {
                    sid = identity.User.Value;
                }
            }
            catch
            {
                sid = Environment.UserName;
            }
            StringBuilder safeSid = new StringBuilder();
            int i;
            for (i = 0; i < sid.Length; i++)
            {
                char c = sid[i];
                safeSid.Append(char.IsLetterOrDigit(c) ? c : '_');
            }
            int sessionId;
            using (Process process = Process.GetCurrentProcess()) { sessionId = process.SessionId; }
            string testSuffix = string.Empty;
            if (IsLifecycleTestMode())
            {
                // Tests may run in the same user session as the installed UI.
                // Scope every named object to both their isolated local data
                // root and test-only registry branch so a test cannot signal,
                // stop, or inspect a real panel instance.
                testSuffix = ".test." + StableScopeHash(GetLocalAppData() + "|" + GetRunRegistryPath());
            }
            return "Local\\AppleEmojiSwitcher.Panel." + safeSid + "." + sessionId.ToString(CultureInfo.InvariantCulture) + testSuffix + "." + item;
        }

        private static string StableScopeHash(string text)
        {
            unchecked
            {
                uint hash = 2166136261U;
                int i;
                for (i = 0; i < text.Length; i++)
                {
                    hash ^= text[i];
                    hash *= 16777619U;
                }
                return hash.ToString("X8", CultureInfo.InvariantCulture);
            }
        }

        private static string CombineUnder(string root, string relative)
        {
            if (string.IsNullOrEmpty(root) || string.IsNullOrEmpty(relative))
            {
                throw new LifecycleException("invalid_path", "路径不能为空。 ");
            }
            string fullRoot = Path.GetFullPath(root).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            string full = Path.GetFullPath(Path.Combine(fullRoot, relative));
            string prefix = fullRoot + Path.DirectorySeparatorChar;
            if (!full.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
            {
                throw new LifecycleException("invalid_path", "路径越出了面板目录。 ");
            }
            return full;
        }

        private static bool PathsEqual(string first, string second)
        {
            return string.Equals(Path.GetFullPath(first).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar), Path.GetFullPath(second).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar), StringComparison.OrdinalIgnoreCase);
        }

        private static void EnsureDirectorySafe(string path)
        {
            EnsureNoReparsePoints(path);
            Directory.CreateDirectory(path);
            EnsureNoReparsePoints(path);
        }

        private static void EnsureNoReparsePoints(string path)
        {
            string full = Path.GetFullPath(path);
            if (File.Exists(full) && (File.GetAttributes(full) & FileAttributes.ReparsePoint) != 0)
            {
                throw new LifecycleException("unsafe_reparse_path", "拒绝使用重解析点文件。 ");
            }
            DirectoryInfo directory = new DirectoryInfo(File.Exists(full) ? Path.GetDirectoryName(full) : full);
            while (directory != null)
            {
                if (directory.Exists && (directory.Attributes & FileAttributes.ReparsePoint) != 0)
                {
                    throw new LifecycleException("unsafe_reparse_path", "拒绝使用包含重解析点的安装路径。 ");
                }
                DirectoryInfo parent = directory.Parent;
                if (parent == null || string.Equals(parent.FullName, directory.FullName, StringComparison.OrdinalIgnoreCase))
                {
                    break;
                }
                directory = parent;
            }
        }

        private static string MakeRelativePath(string root, string fullPath)
        {
            string normalizedRoot = Path.GetFullPath(root).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;
            string normalizedPath = Path.GetFullPath(fullPath);
            if (!normalizedPath.StartsWith(normalizedRoot, StringComparison.OrdinalIgnoreCase))
            {
                throw new LifecycleException("invalid_source_file", "源文件越出了数据目录。 ");
            }
            return normalizedPath.Substring(normalizedRoot.Length);
        }

        private static bool IsManifestEntryAllowed(string entry)
        {
            if (string.IsNullOrEmpty(entry) || Path.IsPathRooted(entry) || entry.IndexOf("..", StringComparison.Ordinal) >= 0)
            {
                return false;
            }
            string normalized = entry.Replace('/', '\\');
            if (string.Equals(normalized, ControllerFileName, StringComparison.OrdinalIgnoreCase) || string.Equals(normalized, CatalogRelativePath, StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
            int i;
            for (i = 0; i < OptionalMetadataFiles.Length; i++)
            {
                if (string.Equals(normalized, OptionalMetadataFiles[i], StringComparison.OrdinalIgnoreCase)) return true;
            }
            return normalized.StartsWith(ImagesRelativePath + "\\", StringComparison.OrdinalIgnoreCase);
        }

        private static void DeleteStagingDirectory(string staging)
        {
            try
            {
                if (!Directory.Exists(staging))
                {
                    return;
                }
                EnsureNoReparsePoints(staging);
                Directory.Delete(staging, true);
            }
            catch
            {
                // A failed cleanup keeps only a uniquely named staging folder;
                // it is never considered user data or an uninstall target.
            }
        }

        private static IDisposable AcquireOperationLock()
        {
            Mutex mutex = new Mutex(false, GetObjectName("operation"));
            bool acquired = false;
            try
            {
                try { acquired = mutex.WaitOne(GetWaitMilliseconds(StopWaitMilliseconds)); }
                catch (AbandonedMutexException) { acquired = true; }
                if (!acquired)
                {
                    throw new LifecycleException("operation_timeout", "另一项面板维护操作尚未完成。 ");
                }
                return new OperationLease(mutex);
            }
            catch
            {
                if (acquired) { try { mutex.ReleaseMutex(); } catch (ApplicationException) { } }
                mutex.Close();
                throw;
            }
        }

        private static void ThrowIfUninstallPending(string installRoot)
        {
            string manifest = CombineUnder(installRoot, ManifestFileName);
            if (!File.Exists(manifest)) return;
            EnsureNoReparsePoints(manifest);
            string[] lines = File.ReadAllLines(manifest, new UTF8Encoding(false));
            int i;
            for (i = 0; i < lines.Length; i++)
            {
                if (lines[i].StartsWith(UninstallPendingPrefix, StringComparison.Ordinal))
                {
                    throw new LifecycleException("uninstall_in_progress", "卸载清理正在进行，不能同时启用面板。 ");
                }
            }
        }

        private static bool HasUninstallPendingToken(string installRoot, string token)
        {
            string manifest = CombineUnder(installRoot, ManifestFileName);
            if (!File.Exists(manifest)) return false;
            EnsureNoReparsePoints(manifest);
            string expected = UninstallPendingPrefix + token;
            string[] lines = File.ReadAllLines(manifest, new UTF8Encoding(false));
            int i;
            for (i = 0; i < lines.Length; i++)
            {
                if (string.Equals(lines[i].Trim(), expected, StringComparison.Ordinal)) return true;
            }
            return false;
        }

        private static bool HasAnyUninstallPending(string installRoot)
        {
            string manifest = CombineUnder(installRoot, ManifestFileName);
            if (!File.Exists(manifest)) return false;
            EnsureNoReparsePoints(manifest);
            string[] lines = File.ReadAllLines(manifest, new UTF8Encoding(false));
            int i;
            for (i = 0; i < lines.Length; i++)
            {
                if (lines[i].StartsWith(UninstallPendingPrefix, StringComparison.Ordinal)) return true;
            }
            return false;
        }

        private static void MarkUninstallPending(string installRoot, string token)
        {
            string manifest = CombineUnder(installRoot, ManifestFileName);
            if (File.Exists(manifest) && (File.GetAttributes(manifest) & FileAttributes.ReparsePoint) != 0)
            {
                throw new LifecycleException("unsafe_reparse_path", "拒绝标记重解析点安装清单。 ");
            }
            File.AppendAllText(manifest, UninstallPendingPrefix + token + Environment.NewLine, new UTF8Encoding(false));
        }

        private static void ClearUninstallPending(string installRoot, string token)
        {
            string manifest = CombineUnder(installRoot, ManifestFileName);
            if (!File.Exists(manifest)) return;
            EnsureNoReparsePoints(manifest);
            string expected = UninstallPendingPrefix + token;
            string[] lines = File.ReadAllLines(manifest, new UTF8Encoding(false));
            StringBuilder kept = new StringBuilder();
            int i;
            for (i = 0; i < lines.Length; i++)
            {
                if (!string.Equals(lines[i].Trim(), expected, StringComparison.Ordinal)) kept.AppendLine(lines[i]);
            }
            File.WriteAllText(manifest, kept.ToString(), new UTF8Encoding(false));
        }

        private static void RecordUninstallFailure(Exception exception)
        {
            string root = GetInstallRoot();
            string userData = CombineUnder(root, "user-data");
            EnsureDirectorySafe(userData);
            string log = CombineUnder(userData, "uninstall-errors.log");
            if (File.Exists(log) && (File.GetAttributes(log) & FileAttributes.ReparsePoint) != 0) return;
            string line = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture) + " " + GetFailureReason(exception) + " " + exception.Message + Environment.NewLine;
            File.AppendAllText(log, line, new UTF8Encoding(false));
        }

        private static void WaitForParentExit(int parentProcessId)
        {
            try
            {
                Process parent = Process.GetProcessById(parentProcessId);
                using (parent)
                {
                    if (!parent.HasExited && !parent.WaitForExit(GetWaitMilliseconds(StopWaitMilliseconds)))
                    {
                        throw new LifecycleException("cleanup_parent_running", "原控制器未在限定时间内退出。 ");
                    }
                }
            }
            catch (ArgumentException)
            {
                // It had already exited before the helper queried its PID.
            }
        }

        private static void ScheduleSelfCleanup(string installRoot)
        {
            string token = Guid.NewGuid().ToString("N");
            string currentController = CombineUnder(GetApplicationBaseDirectory(), ControllerFileName);
            string helper = Path.Combine(Path.GetTempPath(), "AppleEmojiSwitcher-PanelCleanup-" + token + ".exe");
            MarkUninstallPending(installRoot, token);
            try
            {
                File.Copy(currentController, helper, false);
                ProcessStartInfo info = new ProcessStartInfo();
                info.FileName = helper;
                info.Arguments = "cleanup --cleanup-parent " + Process.GetCurrentProcess().Id.ToString(CultureInfo.InvariantCulture) + " --cleanup-token " + token;
                info.UseShellExecute = false;
                info.CreateNoWindow = true;
                info.WindowStyle = ProcessWindowStyle.Hidden;
                Process process = Process.Start(info);
                if (process == null)
                {
                    throw new LifecycleException("cleanup_start_failed", "无法启动卸载清理程序。 ");
                }
                process.Close();
            }
            catch
            {
                ClearUninstallPending(installRoot, token);
                try { if (File.Exists(helper)) File.Delete(helper); } catch { }
                throw;
            }
        }
    }

    internal sealed class OperationLease : IDisposable
    {
        private Mutex _mutex;

        internal OperationLease(Mutex mutex)
        {
            _mutex = mutex;
        }

        public void Dispose()
        {
            Mutex mutex = _mutex;
            _mutex = null;
            if (mutex == null) return;
            try { mutex.ReleaseMutex(); } catch (ApplicationException) { }
            mutex.Close();
        }
    }

    // Each inspection runs in an unloadable reflection-only context.  This
    // keeps identity caching and file handles out of the long-lived tray
    // process, while never executing code from the controller being checked.
    public sealed class EmbeddedControllerInspector : MarshalByRefObject
    {
        public Version ReadPanelVersion(byte[] image, string resourceName, out bool embedded)
        {
            Assembly assembly = Assembly.ReflectionOnlyLoad(image);
            embedded = assembly.GetManifestResourceInfo(resourceName) != null;
            return assembly.EntryPoint != null && assembly.EntryPoint.DeclaringType.FullName == "AesPicker.Program"
                ? assembly.GetName().Version : null;
        }

        public override object InitializeLifetimeService()
        {
            return null;
        }
    }

    internal static class LifecycleNativeMethods
    {
        internal const int MutantOwnerInformation = 1;

        [StructLayout(LayoutKind.Sequential)]
        internal struct MutexOwner
        {
            internal IntPtr ProcessId;
            internal IntPtr ThreadId;
        }

        [DllImport("ntdll.dll")]
        internal static extern int NtQueryMutant(Microsoft.Win32.SafeHandles.SafeWaitHandle handle, int informationClass, out MutexOwner information, int informationLength, IntPtr returnLength);

        [System.Runtime.InteropServices.DllImport("kernel32.dll")]
        internal static extern IntPtr GetConsoleWindow();

        [System.Runtime.InteropServices.DllImport("user32.dll")]
        internal static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    }

#if AES_LIFECYCLE_STUB
    // The build script compiles this only for isolated lifecycle tests, without
    // the WinForms implementation.  It deliberately signals readiness and
    // blocks on the same stop event as the production UI contract.
    internal static class PanelApplication
    {
        public static void Run(string dataRoot, EventWaitHandle stopEvent, EventWaitHandle readyEvent, bool showImmediately)
        {
            if (string.Equals(Environment.GetEnvironmentVariable("AES_PICKER_TEST_UI_FAIL"), "1", StringComparison.Ordinal))
            {
                throw new InvalidOperationException("test UI startup failure");
            }
            readyEvent.Set();
            stopEvent.WaitOne();
        }
    }
#endif
}
