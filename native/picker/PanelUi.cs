using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Threading;
using AppleEmoji.UI;
using Forms = System.Windows.Forms;

namespace AesPicker
{
    public static class PanelApplication
    {
        public static void Run(string dataRoot, EventWaitHandle stopEvent, EventWaitHandle readyEvent, bool showImmediately)
        {
            var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
            var panel = new Picker(Desktop.LoadWindow("Picker"), Catalog.Load(dataRoot), dataRoot);
            using (var show = Lifecycle.TryOpenShowEvent())
            using (var hook = new KeyboardInterceptor())
            using (var tray = new Forms.NotifyIcon())
            using (var icon = System.Drawing.Icon.ExtractAssociatedIcon(System.Reflection.Assembly.GetExecutingAssembly().Location))
            {
                tray.Text = "Apple Emoji Switcher";
                tray.Icon = icon;
                panel.Attach(hook, tray);
                var stopWait = ThreadPool.RegisterWaitForSingleObject(stopEvent,
                    (s, t) => app.Dispatcher.BeginInvoke(new Action(app.Shutdown)), null, Timeout.Infinite, true);
                var showWait = ThreadPool.RegisterWaitForSingleObject(show, (s, t) =>
                {
                    IntPtr target = NativeInput.CaptureForegroundWindow();
                    app.Dispatcher.BeginInvoke(new Action(() => panel.QueueShow(target)));
                }, null, Timeout.Infinite, false);
                try
                {
                    if (showImmediately) panel.QueueShow(NativeInput.CaptureForegroundWindow());
                    app.Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(() => readyEvent.Set()));
                    app.Run();
                }
                finally
                {
                    stopWait.Unregister(null);
                    showWait.Unregister(null);
                    tray.Visible = false;
                    tray.ContextMenuStrip.Dispose();
                    PickerAssets.Dispose();
                }
            }
        }
    }

    internal sealed class Picker
    {
        internal readonly Window Window;
        internal readonly Selection Model;
        internal readonly TextBox Search;
        internal readonly ListBox Results;
        internal readonly List<Cell> Cells = new List<Cell>();
        private readonly TextBlock hint, detail;
        private readonly List<ToggleButton> categories = new List<ToggleButton>();
        private readonly ToggleButton keepOpen;
        private readonly Button favorite, variants, copy;
        private readonly DispatcherTimer release;
        private readonly IntPtr self;
        private IntPtr target;
        private uint targetPid;
        private bool browsingVariants, sending, started;
        private string category = "全部";
        private int selected = -1;
        private int beforeVariants;
        private Cell Active { get { return selected < 0 ? null : Cells[selected]; } }

        internal Picker(Window window, Catalog catalog, string root)
        {
            Window = window;
            Window.WindowStartupLocation = WindowStartupLocation.Manual;
            Window.ShowInTaskbar = false;
            Window.Topmost = true;
            Model = new Selection(catalog, root);
            Search = Find<TextBox>("Search");
            Results = Find<ListBox>("Results");
            hint = Find<TextBlock>("Hint");
            detail = Find<TextBlock>("Detail");
            favorite = Find<Button>("FavoriteButton");
            variants = Find<Button>("VariantsButton");
            copy = Find<Button>("CopyButton");
            keepOpen = Find<ToggleButton>("KeepOpenToggle");
            keepOpen.IsChecked = Preferences.Load().Continuous;
            RoutedEventHandler continuous = delegate
            {
                bool enabled = keepOpen.IsChecked == true;
                if (Preferences.Load().Continuous != enabled) Preferences.Change(p => p.Continuous = enabled);
                Search.Focus();
            };
            keepOpen.Checked += continuous;
            keepOpen.Unchecked += continuous;
            var names = new List<string> { "全部", "最近", "收藏", "最新" };
            names.AddRange(catalog.Groups);
            foreach (string name in names)
            {
                string caption = name == "食物与饮料" ? "饮食" : name.Substring(0, 2);
                var button = new ToggleButton { Content = caption, Tag = name, ToolTip = name, Focusable = false, IsChecked = name == category };
                button.Style = (Style)Window.FindResource("CategoryStyle");
                button.Click += delegate { SetCategory(name); };
                categories.Add(button);
            }
            Find<ItemsControl>("Categories").ItemsSource = categories;
            Results.AddHandler(ButtonBase.ClickEvent, new RoutedEventHandler((s, e) =>
            {
                var button = e.OriginalSource as Button;
                if (button != null && button.Tag is Cell) { Select(((Cell)button.Tag).Index, false); Insert(); }
            }));
            Results.PreviewMouseRightButtonDown += (s, e) =>
            {
                var item = e.OriginalSource as FrameworkElement;
                if (item == null || !(item.DataContext is Cell)) return;
                Select(((Cell)item.DataContext).Index, false);
                if (Active.HasVariants) ToggleVariants(); else ToggleFavorite();
                e.Handled = true;
            };
            Search.TextChanged += delegate { Rebuild(); };
            favorite.Click += delegate { ToggleFavorite(); };
            variants.Click += delegate { ToggleVariants(); };
            copy.Click += delegate { Copy(); };
            Find<Button>("NativeButton").Click += delegate { OpenNative(); };
            Find<Button>("CloseButton").Click += delegate { Hide(); };
            Window.PreviewKeyDown += KeyPressed;
            Window.Deactivated += delegate { if (!sending && Window.IsVisible) Hide(); };
            Window.Closing += (sender, e) =>
            {
                if (!Window.Dispatcher.HasShutdownStarted && Window.IsVisible && !exiting) { e.Cancel = true; Hide(); }
            };
            release = new DispatcherTimer(DispatcherPriority.Input, Window.Dispatcher) { Interval = TimeSpan.FromMilliseconds(12) };
            release.Tick += delegate
            {
                if (NativeInput.AreWindowsKeysDown()) return;
                release.Stop();
                Show();
            };
            self = new WindowInteropHelper(Window).EnsureHandle();
        }

        private bool exiting;
        private T Find<T>(string name) where T : class { return (T)Window.FindName(name); }

        internal void Attach(KeyboardInterceptor hook, Forms.NotifyIcon tray)
        {
            hook.HotkeyPressed += (sender, e) => Window.Dispatcher.BeginInvoke(new Action(() => QueueShow(e.TargetWindow)));
            Action<Preferences> refresh = prefs =>
            {
                hook.EnabledMask = (prefs.Period ? 1 : 0) | (prefs.Semicolon ? 2 : 0);
                keepOpen.IsChecked = prefs.Continuous;
                Desktop.ApplyTheme(prefs);
                if (tray.ContextMenuStrip != null) tray.ContextMenuStrip.Dispose();
                var open = new Forms.ToolStripMenuItem("打开表情面板");
                var windows = new Forms.ToolStripMenuItem("打开 Windows 原生面板");
                var startup = new Forms.ToolStripMenuItem("登录时自动启动");
                var quit = new Forms.ToolStripMenuItem("退出面板");
                IntPtr trayTarget = IntPtr.Zero;
                open.Click += delegate { QueueShow(trayTarget); };
                windows.Click += delegate { Capture(trayTarget); OpenNative(); };
                quit.Click += delegate { exiting = true; Application.Current.Shutdown(); };
                startup.Click += delegate
                {
                    startup.Enabled = false;
                    ThreadPool.QueueUserWorkItem(delegate
                    {
                        var result = Lifecycle.ConfigureStartup(!Lifecycle.IsEnabled());
                        Window.Dispatcher.BeginInvoke(new Action(() =>
                        {
                            startup.Enabled = true;
                            if (!result.Success) tray.ShowBalloonTip(4000, "登录启动", result.Message, Forms.ToolTipIcon.Error);
                        }));
                    });
                };
                var items = new List<Forms.ToolStripItem> { open, windows, new Forms.ToolStripSeparator(), startup };
                string main = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    "Programs", "AppleEmojiSwitcher", "AppleEmojiSwitcher.exe");
                if (File.Exists(main))
                {
                    var manager = new Forms.ToolStripMenuItem("字体与面板设置");
                    manager.Click += delegate { System.Diagnostics.Process.Start(main); };
                    items.Add(manager);
                }
                items.Add(new Forms.ToolStripSeparator());
                items.Add(quit);
                tray.ContextMenuStrip = Tray.Create(prefs.IsDark, items.ToArray());
                tray.ContextMenuStrip.Opening += delegate
                {
                    trayTarget = NativeInput.CaptureForegroundWindow();
                    startup.Checked = Lifecycle.IsEnabled();
                };
            };
            refresh(Preferences.Load());
            Preferences.Watch(Window, refresh);
            tray.DoubleClick += delegate { QueueShow(NativeInput.CaptureForegroundWindow()); };
            tray.Visible = true;
        }

        private void Capture(IntPtr candidate)
        {
            if (candidate == self && Window.IsVisible) return;
            target = candidate == self ? IntPtr.Zero : candidate;
            targetPid = NativeInput.GetWindowProcessId(target);
        }

        internal void QueueShow(IntPtr candidate)
        {
            Capture(candidate);
            if (NativeInput.AreWindowsKeysDown()) release.Start();
            else Show();
        }

        internal void Show()
        {
            if (!started || category == "最近")
            {
                Model.ReloadRecent();
                Rebuild();
            }
            if (!Window.IsActive) Placement.NearCaret(Window, target);
            if (!Window.IsVisible) Window.Show();
            Window.Activate();
            Search.Focus();
            Search.SelectAll();
        }

        internal void Hide()
        {
            release.Stop();
            Window.Hide();
        }

        internal void SetCategory(string name)
        {
            category = name;
            foreach (var item in categories) item.IsChecked = (string)item.Tag == category;
            if (Search.Text.Length != 0) Search.Clear(); else Rebuild();
            Search.Focus();
        }

        internal void Rebuild()
        {
            browsingVariants = false;
            Display(Model.Find(Search.Text, category), 0);
        }

        private void Display(IList<CatalogEntry> list, int initial)
        {
            started = true;
            Cells.Clear();
            selected = -1;
            var rows = new List<List<Cell>>();
            for (int i = 0; i < list.Count; i++)
            {
                if (i % Selection.Columns == 0) rows.Add(new List<Cell>(Selection.Columns));
                var cell = new Cell(Model, list[i], i);
                rows[rows.Count - 1].Add(cell);
                Cells.Add(cell);
            }
            Results.ItemsSource = rows;
            Find<FrameworkElement>("EmptyState").Visibility = Cells.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            hint.Text = browsingVariants ? "选择肤色 · Esc 返回" : "";
            if (Cells.Count == 0)
                hint.Text = Search.Text.Length != 0 ? "试试更短的关键词" :
                    category == "最近" ? "输入过的表情会出现在这里" : "选中表情后点击收藏";
            Select(initial, true);
        }

        internal void Select(int index, bool scroll)
        {
            if (Active != null) Active.Selected = false;
            selected = Cells.Count == 0 ? -1 : Math.Max(0, Math.Min(Cells.Count - 1, index));
            Cell cell = Active;
            favorite.IsEnabled = copy.IsEnabled = cell != null;
            variants.IsEnabled = cell != null && cell.HasVariants;
            if (cell == null) { detail.Text = ""; return; }
            cell.Selected = true;
            detail.Text = cell.Entry.NameZh;
            detail.ToolTip = cell.Label;
            favorite.ToolTip = cell.Favorite ? "取消收藏 (F2)" : "收藏 (F2)";
            favorite.Content = cell.Favorite ? "\uE735" : "\uE734";
            variants.ToolTip = browsingVariants ? "返回 (F3)" : "选择肤色 (F3)";
            if (scroll) Results.ScrollIntoView(Results.Items[selected / Selection.Columns]);
        }

        private void ToggleFavorite()
        {
            var cell = Active;
            if (cell == null) return;
            Model.Favorite(cell.Entry);
            cell.Changed("Favorite");
            if (category == "收藏") Rebuild(); else Select(selected, false);
            hint.Text = cell.Favorite ? "已收藏" : "已取消收藏";
            Search.Focus();
        }

        private void ToggleVariants()
        {
            if (browsingVariants)
            {
                Rebuild();
                Select(beforeVariants, true);
            }
            else if (Active != null && Active.HasVariants)
            {
                beforeVariants = selected;
                browsingVariants = true;
                var items = Model.Variants(Active.Entry);
                Display(items, items.IndexOf(Active.Entry));
            }
            Search.Focus();
        }

        private void Insert()
        {
            if (Active == null || sending) return;
            var entry = Active.Entry;
            bool choose = browsingVariants;
            string reason;
            sending = true;
            try
            {
                bool stay = keepOpen.IsChecked == true;
                if (!stay) Hide();
                if (!NativeInput.TryInsertUnicode(target, targetPid, entry.Sequence, out reason))
                {
                    Show();
                    hint.Text = reason + " 可点复制。";
                    hint.ToolTip = hint.Text;
                    return;
                }
                Model.Inserted(entry);
                if (choose)
                {
                    Model.Choose(entry);
                    ToggleVariants();
                }
                if (stay)
                {
                    Window.Activate();
                    Search.Focus();
                    Search.SelectAll();
                    hint.Text = "已输入 " + entry.NameZh;
                }
            }
            finally { sending = false; }
        }

        private void Copy()
        {
            if (Active == null) return;
            try
            {
                Clipboard.SetText(Active.Entry.Sequence);
                if (browsingVariants) { Model.Choose(Active.Entry); ToggleVariants(); }
                hint.Text = "已复制";
            }
            catch (ExternalException) { hint.Text = "剪贴板正忙，请重试"; }
        }

        private void OpenNative()
        {
            Hide();
            string reason;
            bool uncertain;
            if (!NativeInput.OpenNativePanel(target, targetPid, out reason, out uncertain))
            {
                Show();
                hint.Text = reason;
            }
        }

        private void KeyPressed(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.ImeProcessed || e.Key == Key.DeadCharProcessed) return;
            if (e.Key == Key.Escape) { if (browsingVariants) ToggleVariants(); else Hide(); }
            else if (e.Key == Key.C && Keyboard.Modifiers == ModifierKeys.Control && Search.SelectionLength == 0) Copy();
            else if (Keyboard.Modifiers != ModifierKeys.None) return;
            else if (e.Key == Key.Enter && (Search.IsKeyboardFocused || Results.IsKeyboardFocusWithin)) Insert();
            else if (e.Key == Key.Down || e.Key == Key.Up) Select(selected + (e.Key == Key.Down ? 8 : -8), true);
            else if ((e.Key == Key.Left || e.Key == Key.Right) && (!Search.IsKeyboardFocused || Search.Text.Length == 0))
                Select(selected + (e.Key == Key.Right ? 1 : -1), true);
            else if (e.Key == Key.PageDown || e.Key == Key.PageUp) Select(selected + (e.Key == Key.PageDown ? 32 : -32), true);
            else if (e.Key == Key.F2) ToggleFavorite();
            else if (e.Key == Key.F3) ToggleVariants();
            else return;
            e.Handled = true;
        }
    }
}
