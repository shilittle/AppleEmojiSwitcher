using System;
using System.Diagnostics;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using AppleEmoji.UI;

namespace AppleEmoji
{
    internal sealed class Manager
    {
        internal readonly Window Window;
        private FontState state;
        private PanelState panel;
        private bool fontBusy, panelBusy, previewBusy, loadingSettings;
        private string checkedHash, action;
        private readonly Button primary, restart, verify, refresh, previewButton, open, toggle, upgrade;
        private readonly ToggleButton startup, period, semicolon, continuous;
        private readonly ComboBox themes;
        private readonly TextBox input;
        private readonly TextBlock notice;
        private readonly Preview samples;
        private bool closing;
        private string panelVersion;
        private bool canUsePreview;

        private T Find<T>(string name) where T : class { return (T)Window.FindName(name); }
        private Button Button(string name) { return Find<Button>(name); }
        private TextBlock Label(string name) { return Find<TextBlock>(name); }
        private static Visibility Visible(bool show) { return show ? Visibility.Visible : Visibility.Collapsed; }

        internal Manager(Window window)
        {
            Window = window;
            primary = Button("PrimaryButton");
            restart = Button("RestartButton");
            verify = Button("VerifyButton");
            refresh = Button("RefreshButton");
            open = Button("OpenPanelButton");
            toggle = Button("PanelToggleButton");
            upgrade = Button("UpgradePanelButton");
            previewButton = Button("PreviewButton");
            input = Find<TextBox>("SampleInput");
            input.Clear();
            input.TextChanged += delegate { UpdateInput(); };
            input.GotKeyboardFocus += delegate { input.SelectAll(); };
            notice = Label("Notice");
            startup = Find<ToggleButton>("StartupToggle");
            period = Find<ToggleButton>("PeriodToggle");
            semicolon = Find<ToggleButton>("SemicolonToggle");
            continuous = Find<ToggleButton>("ContinuousToggle");
            themes = Find<ComboBox>("ThemeChoice");
            samples = Preview.Samples();
            SetPreview(samples);
            Label("FontTitle").Text = "正在检查字体";
            Label("FontSubtitle").Text = "正在读取 Windows 字体与备份";
            Label("PanelStatus").Text = "正在检查面板";
            Label("VersionInfo").Text = "Apple Emoji Switcher  " + typeof(Manager).Assembly.GetName().Version.ToString(3) +
                "    ·    " + Preview.Version;
            restart.Visibility = upgrade.Visibility = Visibility.Collapsed;
            Find<FrameworkElement>("ProgressArea").Visibility = Visibility.Collapsed;
            notice.Text = "";
            UpdateButtons();
            PanelButtons();
            primary.Click += async delegate { await ChangeFont(); };
            refresh.Click += async delegate { notice.Text = ""; await Task.WhenAll(RefreshFont(true), RefreshPanel("status")); };
            verify.Click += async delegate { await Operate("Verify", false); };
            restart.Click += delegate
            {
                if (state.RestartRequired && Confirm("重启电脑", "请先保存正在进行的工作。现在重启 Windows 吗？"))
                    Process.Start(Backend.Info(Path.Combine(Environment.SystemDirectory, "shutdown.exe"), "/r /t 0"));
            };
            input.PreviewKeyDown += async (s, e) =>
            {
                if (e.Key == Key.Enter && previewButton.IsEnabled) { e.Handled = true; await RenderPreview(); }
            };
            previewButton.Click += async delegate { await RenderPreview(); };
            Button("ResetSamplesButton").Click += delegate { input.Clear(); SetPreview(samples); input.Focus(); };
            Button("ReportButton").Click += delegate { Reveal(state.DisplayReport); };
            Button("ReportButton").Content = "查看显示报告";
            Button("CoverageButton").Click += delegate { Reveal(state.CoveragePath); };
            Button("LogButton").Click += delegate { Reveal(state.LogPath); };
            open.Click += async delegate { await OpenPanel(); };
            toggle.Click += async delegate { await RefreshPanel(panel.running ? "stop" : "start"); };
            upgrade.Click += async delegate { await RefreshPanel("upgrade"); };
            OnToggle(startup, async enabled => await RefreshPanel(enabled ? "startup-on" : "startup-off"));
            OnToggle(period, enabled => ChangePreferences(p => p.Period = enabled));
            OnToggle(semicolon, enabled => ChangePreferences(p => p.Semicolon = enabled));
            OnToggle(continuous, enabled => ChangePreferences(p => p.Continuous = enabled));
            themes.SelectionChanged += delegate { if (!loadingSettings) ChangePreferences(p => p.Theme = themes.SelectedIndex); };
            Button("ClearRecentButton").Click += delegate
            {
                if (!Confirm("清空最近使用", "清空最近输入的表情记录？收藏和肤色偏好会保留。")) return;
                try { File.Delete(Preferences.RecentPath); Label("PanelDetail").Text = "已清空最近使用"; }
                catch (IOException ex) { Label("PanelDetail").Text = ex.Message; }
                catch (UnauthorizedAccessException ex) { Label("PanelDetail").Text = ex.Message; }
            };
            Apply(Preferences.Load());
            Preferences.Watch(Window, Apply);
        }

        internal void Connect()
        {
            Window.Loaded += async delegate
            {
                await Task.WhenAll(RefreshFont(true), RefreshPanel("status"));
            };
            Window.Activated += async delegate
            {
                if (panel != null && !panelBusy) await RefreshPanel("status");
            };
            Window.Closing += (s, e) =>
            {
                if (fontBusy && action != null)
                {
                    e.Cancel = true;
                    notice.Text = "正在处理字体，请等本次操作结束后再关闭。";
                }
                else closing = true;
            };
        }

        private void OnToggle(ToggleButton button, Action<bool> change)
        {
            RoutedEventHandler changed = delegate
            {
                if (!loadingSettings && !(button == startup && panelBusy)) change(button.IsChecked == true);
            };
            button.Checked += changed;
            button.Unchecked += changed;
        }

        private void ChangePreferences(Action<Preferences> update)
        {
            try { Preferences.Change(update); Apply(Preferences.Load()); }
            catch (IOException ex) { notice.Text = ex.Message; }
            catch (UnauthorizedAccessException ex) { notice.Text = ex.Message; }
        }

        private void Apply(Preferences prefs)
        {
            loadingSettings = true;
            Desktop.ApplyTheme(prefs);
            period.IsChecked = prefs.Period;
            semicolon.IsChecked = prefs.Semicolon;
            continuous.IsChecked = prefs.Continuous;
            themes.SelectedIndex = prefs.Theme;
            loadingSettings = false;
        }

        private void UpdateInput()
        {
            var thumbnails = Find<ItemsControl>("InputSamples");
            thumbnails.ItemsSource = null;
            input.ClearValue(Control.ForegroundProperty);
            if (String.IsNullOrWhiteSpace(input.Text)) { SetPreview(samples); return; }
            try
            {
                var icons = Preview.InputImages(input.Text);
                thumbnails.ItemsSource = icons;
                input.Foreground = System.Windows.Media.Brushes.Transparent;
                Label("PreviewNote").Text = state == null ? "正在检查字体…" :
                    canUsePreview ? "已选择 " + icons.Length + " 个表情，按 Enter 预览" :
                    "需要可用的 Windows 原生字体才能对比。";
            }
            catch (InvalidDataException ex) { Label("PreviewNote").Text = ex.Message; }
        }

        private void SetPreview(Preview preview)
        {
            Find<ItemsControl>("WindowsSamples").ItemsSource = preview.Windows;
            Find<ItemsControl>("AppleSamples").ItemsSource = preview.Apple;
            Label("PreviewNote").Text = preview.Note;
        }

        private async Task RenderPreview()
        {
            if (previewBusy || state == null) return;
            previewBusy = true;
            UpdateButtons();
            string text = input.Text;
            Label("PreviewNote").Text = "正在用两款字体绘制…";
            try { SetPreview(await Task.Run(() => Preview.Custom(text, state))); }
            catch (Exception ex) { Label("PreviewNote").Text = "预览未完成 · " + ex.Message; }
            finally { previewBusy = false; UpdateButtons(); }
        }

        private void Reveal(string path)
        {
            if (!File.Exists(path)) { notice.Text = "未找到记录，请刷新后重试。"; return; }
            Process.Start(Backend.Info(Path.Combine(Environment.SystemDirectory, "notepad.exe"), "\"" + path + "\""));
        }

        private bool Confirm(string title, string message)
        {
            return MessageBox.Show(Window, message, title, MessageBoxButton.YesNo, MessageBoxImage.Question,
                MessageBoxResult.No) == MessageBoxResult.Yes;
        }

        private void UpdateButtons()
        {
            primary.IsEnabled = !fontBusy && state != null && (state.CanApply || state.CanRestore || state.CanCancel);
            refresh.IsEnabled = !fontBusy;
            restart.IsEnabled = !fontBusy && state != null && state.RestartRequired;
            verify.IsEnabled = !fontBusy && state != null && (state.Installed || state.Original);
            previewButton.IsEnabled = !previewBusy && canUsePreview;
            input.IsReadOnly = previewBusy;
            Button("ResetSamplesButton").IsEnabled = !previewBusy;
            Button("LogButton").IsEnabled = state != null && File.Exists(state.LogPath);
            Button("ReportButton").IsEnabled = state != null && File.Exists(state.DisplayReport);
            Button("CoverageButton").IsEnabled = state != null && File.Exists(state.CoveragePath);
        }

        internal void ShowState(FontState value)
        {
            bool initial = state == null;
            state = value;
            bool pinned = state.InstallationMode == "Pinned";
            string title, subtitle;
            switch (state.Status)
            {
                case "Original": case "OriginalWithBackup":
                    title = "正在使用 Windows 表情";
                    subtitle = "切换后在使用系统字体的应用中显示 Apple 表情";
                    break;
                case "Installed":
                    title = "Apple Emoji 已启用";
                    subtitle = pinned ? "正在使用 Apple 原版字体" : "Apple 字形优先，缺少的表情由 Windows 补齐";
                    if (!state.VerificationPassed) subtitle = "字体文件或权限未通过检查，请查看详情";
                    break;
                case "PendingInstall": case "PendingRestore":
                    title = state.Status == "PendingInstall" ? "重启后启用 Apple Emoji" : "重启后恢复 Windows 表情";
                    subtitle = "保存工作后重启电脑，重启前仍可取消。";
                    break;
                case "Cancelling":
                    title = "取消操作尚未完成"; subtitle = "请继续取消，完成文件清理和权限恢复。"; break;
                case "VerificationFailed":
                    title = "字体核验未通过"; subtitle = "当前文件或权限与安装记录不一致。"; break;
                case "Finalizing":
                    title = "正在完成字体切换";
                    subtitle = "等待 Windows 完成文件权限恢复，稍后刷新状态。";
                    break;
                case "Unsupported":
                    title = "当前系统不受支持"; subtitle = "需要 Windows 10 或 11 的 x64 系统"; break;
                case "ExternalDrift": case "BackupCorrupt": case "MissingOriginalBackup":
                case "NoTrustedOriginalBackup": case "BackupSkipped":
                    title = "当前字体来源待确认";
                    subtitle = state.BackupValid ? "字体与原有记录不同，切换会保留原生备份。" : "切换前请确认恢复条件。";
                    break;
                default:
                    title = state.CanCancel ? "取消操作尚未完成" : "字体状态需要检查";
                    subtitle = state.Reason;
                    break;
            }
            Label("FontTitle").Text = title;
            Label("FontSubtitle").Text = subtitle;
            Label("BackupText").Text = state.BackupValid ? "原生备份已验证" :
                state.Original && state.Status == "Original" ? "首次切换时备份" : "无有效备份，无法恢复";
            Label("BackupText").ToolTip = state.BackupValid ? state.BackupPath : state.Warning;
            Label("SystemInfo").Text = String.Format("Windows {0}  ·  x64  ·  Build {1}", state.Build >= 22000 ? "11" : "10", state.Build);
            Label("VerificationText").Text = Summary.Verification(state);
            Label("VerificationText").ToolTip = state.VerificationReason;
            primary.Content = state.CanCancel ? (state.RestartRequired ? "取消待重启操作" : "继续取消操作") :
                state.Installed ? "恢复 Windows" : state.CanApply ? "切换到 Apple" : "暂不可切换";
            restart.Visibility = Visible(state.RestartRequired && state.Status != "Cancelling");
            canUsePreview = state.BackupValid || state.Original;
            if (initial && input.Text.Length > 0) UpdateInput();
            UpdateButtons();
        }

        private async Task<bool> ReadState()
        {
            try
            {
                var next = await Backend.Inspect();
                if (closing) return false;
                ShowState(next);
                string summary = await Task.Run(() => Summary.Coverage(next));
                Label("CoverageText").Text = summary;
                return true;
            }
            catch (Exception ex)
            {
                state = null;
                Label("FontTitle").Text = "未能读取字体状态";
                Label("FontSubtitle").Text = "请刷新重试";
                notice.Text = ex.Message;
                return false;
            }
        }

        private async Task RefreshFont(bool automatic)
        {
            if (fontBusy) return;
            fontBusy = true;
            UpdateButtons();
            bool ok = await ReadState();
            fontBusy = false;
            UpdateButtons();
            if (ok && automatic && state.Installed && state.VerificationPassed && state.InstallationMode == "Built" &&
                state.DisplayStatus == "none" && checkedHash != state.CurrentHash && !closing)
                await Operate("Verify", false);
        }

        private async Task ChangeFont()
        {
            var originalState = state;
            await RefreshFont(false);
            if (state == null || state.Status != originalState.Status || state.CurrentHash != originalState.CurrentHash)
            {
                notice.Text = "系统状态已更新，请重新确认。";
                return;
            }
            if (state.CanCancel) await Operate("Cancel", false);
            else if (state.CanRestore)
            {
                if (Confirm("恢复 Windows 表情", "使用已验证的本机原生备份恢复字体，重启后生效。现在安排恢复吗？"))
                    await Operate("Restore", false);
            }
            else if (state.CanApply)
            {
                if (state.NeedsConfirmation && !Confirm("确认替换字体", state.Warning +
                    (state.UsePinnedApple ? "\n\n本次将直接安装 Apple 原版字体。" : "") + "\n\n继续吗？")) return;
                await Operate("Apply", state.NeedsConfirmation && !state.BackupValid);
            }
        }

        private async Task Operate(string operation, bool consent)
        {
            if (fontBusy) return;
            fontBusy = true;
            action = operation;
            if (operation == "Verify") checkedHash = state.CurrentHash;
            notice.Text = "";
            UpdateButtons();
            var area = Find<FrameworkElement>("ProgressArea");
            var progress = Find<ProgressBar>("Progress");
            progress.Value = 0;
            area.Visibility = Visibility.Visible;
            Label("ProgressText").Text = operation == "Verify" ? "检查字体与显示效果…" : "正在准备…";
            try
            {
                var result = await Backend.Run(operation, consent, new Progress<ProgressInfo>(p =>
                {
                    progress.Value = p.Percent;
                    Label("ProgressText").Text = p.Message;
                }));
                notice.Text = result.Message;
            }
            catch (Exception ex) { notice.Text = ex.Message; }
            finally
            {
                area.Visibility = Visibility.Collapsed;
                action = null;
                fontBusy = false;
            }
            await RefreshFont(false);
        }

        private void PanelButtons()
        {
            open.IsEnabled = toggle.IsEnabled = startup.IsEnabled = upgrade.IsEnabled = panel != null && !panelBusy;
        }

        private async Task RefreshPanel(string command)
        {
            if (panelBusy) return;
            panelBusy = true;
            PanelButtons();
            try
            {
                if (command != "status")
                {
                    Label("PanelDetail").Text = "正在更新面板状态…";
                    await Backend.Panel(command);
                }
                panel = await Backend.Panel("status");
                if (panelVersion == null) panelVersion = new Version(FileVersionInfo.GetVersionInfo(Backend.PanelExe).FileVersion).ToString(3);
                bool needsUpgrade = panel.installed && !String.IsNullOrEmpty(panel.installedVersion) &&
                    new Version(panel.installedVersion) < new Version(panelVersion);
                startup.IsChecked = panel.startupRegistered;
                Label("PanelStatus").Text = panel.running ? (panel.ready ? "面板正在运行" : "面板正在启动") : "面板未运行";
                Label("PanelDetail").Text = (panel.running ? "当前版本 " + panel.runningVersion : panel.installed ?
                    "已安装 " + panel.installedVersion : "可直接使用便携面板") + (panel.startupRegistered ? "  ·  已启用登录启动" : "");
                toggle.Content = panel.running ? "退出面板" : "启动面板";
                upgrade.Visibility = Visible(needsUpgrade);
                upgrade.Content = "升级面板";
            }
            catch (Exception ex)
            {
                if (panel != null) startup.IsChecked = panel.startupRegistered;
                Label("PanelDetail").Text = ex.Message;
            }
            finally { panelBusy = false; PanelButtons(); }
        }

        private async Task OpenPanel()
        {
            if (!panel.ready) await RefreshPanel("start");
            if (panel == null || !panel.ready) return;
            ((TabControl)Window.Content).SelectedIndex = 0;
            Window.UpdateLayout();
            input.Focus();
            try { await Backend.Panel("show"); }
            catch (Exception ex) { notice.Text = ex.Message; }
        }
    }
}
