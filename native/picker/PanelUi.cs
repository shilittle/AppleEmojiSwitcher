using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace AesPicker
{
    public static class PanelApplication
    {
        public static void Run(string dataRoot, EventWaitHandle stopEvent, EventWaitHandle readyEvent, bool showImmediately)
        {
            if (readyEvent == null) throw new ArgumentNullException("readyEvent");
            Catalog catalog = Catalog.Load(dataRoot);
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            using (PickerForm form = new PickerForm(catalog, dataRoot, stopEvent))
            using (KeyboardInterceptor hook = new KeyboardInterceptor())
            using (ApplicationContext context = new ApplicationContext())
            {
                form.FormClosed += delegate { context.ExitThread(); };
                form.AttachHook(hook);
                IntPtr ignored = form.Handle; // Create the handle before hook callbacks can request BeginInvoke.
                form.StartStopWatch();
                if (showImmediately) form.QueueShow(NativeInput.CaptureForegroundWindow());
                readyEvent.Set(); // Catalog and keyboard hook both succeeded.
                Application.Run(context);
            }
        }
    }

    internal sealed class PickerForm : Form
    {
        private const int TilesPerPage = 240;
        private readonly Catalog _catalog;
        private readonly string _dataRoot;
        private readonly EventWaitHandle _stopEvent;
        private readonly TextBox _search;
        private readonly FlowLayoutPanel _categories;
        private readonly FlowLayoutPanel _grid;
        private readonly ToolTip _toolTip;
        private readonly Label _notice;
        private readonly Label _details;
        private readonly FlowLayoutPanel _commands;
        private readonly Button _copy;
        private readonly Button _native;
        private readonly Button _previousPage;
        private readonly Button _nextPage;
        private readonly NotifyIcon _tray;
        private readonly List<string> _recentIds = new List<string>();
        private readonly List<EmojiTileButton> _tiles = new List<EmojiTileButton>();
        private readonly System.Windows.Forms.Timer _releaseTimer;
        private readonly System.Windows.Forms.Timer _stopTimer;
        private readonly System.Windows.Forms.Timer _showTimer;
        private readonly EventWaitHandle _showEvent;
        private string _category = "全部";
        private int _selectedIndex = -1;
        private int _page;
        private IntPtr _targetWindow = IntPtr.Zero;
        private uint _targetProcessId;
        private IntPtr _pendingTarget = IntPtr.Zero;
        private uint _pendingTargetProcessId;
        private bool _exitRequested;
        private bool _controlsInitialized;
        private bool _copyStyleKnown;
        private bool _copyStyleEnabled;
        private float _uiScale = 1F;

        internal PickerForm(Catalog catalog, string dataRoot, EventWaitHandle stopEvent)
        {
            _catalog = catalog;
            _dataRoot = dataRoot;
            _stopEvent = stopEvent;
            AutoScaleDimensions = new SizeF(96F, 96F);
            AutoScaleMode = AutoScaleMode.Dpi;
            Text = "Emoji 面板";
            DoubleBuffered = true;
            string executable = System.Reflection.Assembly.GetExecutingAssembly().Location;
            if (!String.IsNullOrEmpty(executable) && File.Exists(executable))
                Icon = Icon.ExtractAssociatedIcon(executable);
            StartPosition = FormStartPosition.CenterScreen;
            MinimumSize = new Size(610, 420);
            Size = new Size(744, 540);
            KeyPreview = true;
            ShowInTaskbar = false;
            Font = PickerTheme.UiFont;
            BackColor = PickerTheme.Surface;
            ForeColor = PickerTheme.Text;

            TableLayoutPanel layout = new TableLayoutPanel();
            layout.Dock = DockStyle.Fill;
            layout.Padding = new Padding(14, 12, 14, 10);
            layout.ColumnCount = 1;
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            layout.RowCount = 6;
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            Controls.Add(layout);

            TableLayoutPanel header = new TableLayoutPanel();
            header.AutoSize = true;
            header.Dock = DockStyle.Fill;
            header.ColumnCount = 2;
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            header.Margin = new Padding(0, 0, 0, 8);
            Label title = new Label();
            title.AutoSize = true;
            title.Text = "表情";
            title.Font = PickerTheme.TitleFont;
            title.Margin = new Padding(0);
            title.ForeColor = PickerTheme.Text;
            Label hints = new Label();
            hints.AutoSize = true;
            hints.Text = "Enter 输入 · Ctrl+C 复制 · Esc 收起";
            hints.ForeColor = PickerTheme.TextFaint;
            hints.Font = PickerTheme.SmallFont;
            hints.Anchor = AnchorStyles.Right | AnchorStyles.Bottom;
            hints.Margin = new Padding(12, 0, 0, 3);
            header.Controls.Add(title, 0, 0);
            header.Controls.Add(hints, 1, 0);
            layout.Controls.Add(header, 0, 0);

            SearchBoxPanel searchBox = new SearchBoxPanel();
            searchBox.Height = 42;
            searchBox.Dock = DockStyle.Fill;
            searchBox.Padding = new Padding(13, 9, 13, 8);
            searchBox.Margin = new Padding(0, 0, 0, 8);
            _search = new TextBox();
            _search.Dock = DockStyle.Fill;
            _search.BorderStyle = BorderStyle.None;
            _search.BackColor = PickerTheme.SurfaceRaised;
            _search.ForeColor = PickerTheme.Text;
            _search.Font = PickerTheme.SearchFont;
            _search.PlaceholderTextCompat("搜索中文、英文、关键词或码位，多个词同时匹配");
            _search.Enter += delegate { searchBox.Invalidate(); };
            _search.Leave += delegate { searchBox.Invalidate(); };
            _search.TextChanged += delegate { _page = 0; RebuildGrid(); };
            searchBox.Controls.Add(_search);
            layout.Controls.Add(searchBox, 0, 1);

            _categories = new FlowLayoutPanel();
            _categories.AutoSize = true;
            _categories.WrapContents = true;
            _categories.Dock = DockStyle.Top;
            _categories.Padding = new Padding(0);
            _categories.Margin = new Padding(0, 0, 0, 4);
            layout.Controls.Add(_categories, 0, 2);
            BuildCategories();

            _notice = new Label();
            _notice.AutoSize = false;
            _notice.Height = 20;
            _notice.Dock = DockStyle.Fill;
            _notice.AutoEllipsis = true;
            _notice.Font = PickerTheme.SmallFont;
            _notice.TextAlign = ContentAlignment.MiddleLeft;
            _notice.ForeColor = PickerTheme.TextMuted;
            _notice.Padding = new Padding(2, 0, 2, 2);
            _notice.Text = "输入后如显示为方框，说明目标应用当前字体未覆盖该表情。";
            layout.Controls.Add(_notice, 0, 3);

            _grid = new FlowLayoutPanel();
            _grid.Dock = DockStyle.Fill;
            _grid.AutoScroll = true;
            _grid.WrapContents = true;
            _grid.Padding = new Padding(5, 3, 5, 3);
            _grid.BorderStyle = BorderStyle.None;
            _grid.BackColor = PickerTheme.Surface;
            _grid.Margin = new Padding(0, 2, 0, 4);
            _grid.Resize += delegate { ResizeEmptyState(); RefreshSelection(); };
            layout.Controls.Add(_grid, 0, 4);

            TableLayoutPanel footer = new TableLayoutPanel();
            footer.AutoSize = true;
            footer.Dock = DockStyle.Fill;
            footer.ColumnCount = 1;
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            footer.RowCount = 2;
            footer.RowStyles.Add(new RowStyle(SizeType.Absolute, 22));
            footer.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            footer.Margin = new Padding(0, 2, 0, 0);

            _details = new Label();
            _details.AutoSize = false;
            _details.AutoEllipsis = true;
            _details.Dock = DockStyle.Fill;
            _details.Name = "selectionDetails";
            _details.ForeColor = PickerTheme.TextMuted;
            _details.Font = PickerTheme.SmallFont;
            _details.TextAlign = ContentAlignment.MiddleLeft;
            _details.Margin = new Padding(0);
            footer.Controls.Add(_details, 0, 0);

            _commands = new FlowLayoutPanel();
            _commands.AutoSize = true;
            _commands.Dock = DockStyle.Fill;
            _commands.WrapContents = false;
            _commands.FlowDirection = FlowDirection.RightToLeft;
            _commands.Margin = new Padding(0);
            Button close = new Button();
            close.Text = "关闭";
            close.AutoSize = true;
            PickerTheme.StyleCommandButton(close);
            close.Click += delegate { HidePanel(); };
            _commands.Controls.Add(close);
            _native = new Button();
            _native.Text = "原生面板";
            _native.AutoSize = true;
            PickerTheme.StyleCommandButton(_native);
            _native.Click += delegate { ReturnToNativePanel(); };
            _commands.Controls.Add(_native);
            _nextPage = new Button();
            _nextPage.Text = "下一页";
            _nextPage.AutoSize = true;
            PickerTheme.StyleCommandButton(_nextPage);
            _nextPage.Click += delegate { _page++; RebuildGrid(); };
            _commands.Controls.Add(_nextPage);
            _previousPage = new Button();
            _previousPage.Text = "上一页";
            _previousPage.AutoSize = true;
            PickerTheme.StyleCommandButton(_previousPage);
            _previousPage.Click += delegate { if (_page > 0) { _page--; RebuildGrid(); } };
            _commands.Controls.Add(_previousPage);
            _copy = new Button();
            _copy.Text = "复制";
            _copy.AutoSize = true;
            PickerTheme.StylePrimaryButton(_copy, false);
            _copy.Click += delegate { CopySelected(); };
            _commands.Controls.Add(_copy);
            footer.Controls.Add(_commands, 0, 1);
            layout.Controls.Add(footer, 0, 5);
            layout.SizeChanged += delegate
            {
                int contentWidth = Math.Max(300, layout.ClientSize.Width - layout.Padding.Horizontal - 8);
                _categories.MaximumSize = new Size(contentWidth, 0);
            };

            _toolTip = new ToolTip { AutoPopDelay = 8000, InitialDelay = 250, ReshowDelay = 120 };
            _releaseTimer = new System.Windows.Forms.Timer();
            _releaseTimer.Interval = 20;
            _releaseTimer.Tick += ReleaseTimerTick;
            _stopTimer = new System.Windows.Forms.Timer();
            _stopTimer.Interval = 250;
            _stopTimer.Tick += StopTimerTick;
            _showEvent = Lifecycle.TryOpenShowEvent();
            _showTimer = new System.Windows.Forms.Timer();
            _showTimer.Interval = 120;
            _showTimer.Tick += ShowTimerTick;
            _tray = CreateTrayIcon();
            FormClosing += FormClosingHandler;
            KeyDown += PickerKeyDown;
            _controlsInitialized = true;
            RebuildGrid();
        }

        internal void AttachHook(KeyboardInterceptor hook)
        {
            hook.HotkeyPressed += HookHotkeyPressed;
        }

        internal void StartStopWatch()
        {
            if (_stopEvent != null) _stopTimer.Start();
            if (_showEvent != null) _showTimer.Start();
        }

        internal void QueueShow(IntPtr target)
        {
            if (IsDisposed) return;
            if (InvokeRequired)
            {
                BeginInvoke(new Action<IntPtr>(QueueShow), target);
                return;
            }
            _pendingTarget = IntPtr.Zero;
            _pendingTargetProcessId = 0;
            if (target != IntPtr.Zero && target != Handle)
            {
                uint processId = NativeInput.GetWindowProcessId(target);
                if (processId != 0)
                {
                    _pendingTarget = target;
                    _pendingTargetProcessId = processId;
                }
            }
            _releaseTimer.Start();
        }

        private void HookHotkeyPressed(object sender, HotkeyPressedEventArgs e)
        {
            QueueShow(e.TargetWindow);
        }

        private void ReleaseTimerTick(object sender, EventArgs e)
        {
            if (NativeInput.AreWindowsKeysDown()) return;
            _releaseTimer.Stop();
            if (_pendingTarget != IntPtr.Zero && _pendingTargetProcessId != 0)
            {
                _targetWindow = _pendingTarget;
                _targetProcessId = _pendingTargetProcessId;
            }
            else
            {
                _targetWindow = IntPtr.Zero;
                _targetProcessId = 0;
            }
            _pendingTarget = IntPtr.Zero;
            _pendingTargetProcessId = 0;
            ShowPanel();
        }

        private void StopTimerTick(object sender, EventArgs e)
        {
            if (_stopEvent != null && _stopEvent.WaitOne(0))
            {
                _exitRequested = true;
                Close();
            }
        }

        private void ShowTimerTick(object sender, EventArgs e)
        {
            if (_showEvent != null && _showEvent.WaitOne(0)) QueueShow(NativeInput.CaptureForegroundWindow());
        }

        private void ShowPanel()
        {
            ShowInTaskbar = true;
            if (!Visible) Show();
            Activate();
            _search.Focus();
            _search.SelectAll();
            RefreshSelection();
        }

        private void HidePanel()
        {
            _releaseTimer.Stop();
            Hide();
            ShowInTaskbar = false;
        }

        private void BuildCategories()
        {
            AddCategory("全部");
            AddCategory("最新");
            AddCategory("最近");
            foreach (string group in _catalog.Groups) AddCategory(group);
        }

        private void AddCategory(string name)
        {
            Button button = new CategoryPillButton();
            button.Text = name;
            button.AutoSize = true;
            button.Tag = name;
            button.Margin = new Padding(0, 0, 6, 6);
            PickerTheme.StyleCategoryButton(button, String.Equals(name, _category, StringComparison.Ordinal));
            button.Click += delegate(object sender, EventArgs args)
            {
                _category = (string)((Button)sender).Tag;
                _page = 0;
                RebuildGrid();
            };
            _categories.Controls.Add(button);
        }

        private void RebuildGrid()
        {
            if (!_controlsInitialized || _grid == null || _search == null || _toolTip == null ||
                _notice == null || _previousPage == null || _nextPage == null) return;
            _tiles.Clear();
            _grid.SuspendLayout();
            try
            {
                while (_grid.Controls.Count > 0)
                {
                    Control old = _grid.Controls[0];
                    _grid.Controls.RemoveAt(0);
                    old.Dispose();
                }
                IList<CatalogEntry> entries = _catalog.Search(_search.Text, _category, _recentIds);
                int pageCount = Math.Max(1, (entries.Count + TilesPerPage - 1) / TilesPerPage);
                if (_page >= pageCount) _page = pageCount - 1;
                int start = _page * TilesPerPage;
                int end = Math.Min(entries.Count, start + TilesPerPage);
                for (int entryIndex = start; entryIndex < end; entryIndex++)
                {
                    CatalogEntry entry = entries[entryIndex];
                    EmojiTileButton tile = new EmojiTileButton(entry, LoadPreview(entry));
                    if (Math.Abs(_uiScale - 1F) > 0.01F) tile.Scale(new SizeF(_uiScale, _uiScale));
                    tile.Click += TileClick;
                    tile.Enter += TileEnter;
                    _toolTip.SetToolTip(tile, entry.DisplayName + "\r\n" + entry.CodePoints);
                    _tiles.Add(tile);
                    _grid.Controls.Add(tile);
                }
                _selectedIndex = _tiles.Count == 0 ? -1 : 0;
                if (_tiles.Count == 0)
                {
                    string query = _search.Text.Trim();
                    if (String.Equals(_category, "最近", StringComparison.Ordinal) && query.Length == 0)
                        _notice.Text = "还没有最近输入过的表情；输入任意表情后会出现在这里。";
                    else if (query.Length > 0)
                        _notice.Text = "没有找到匹配的表情。可减少关键词，或切换到「全部」分类。";
                    else
                        _notice.Text = "这个分类暂时没有可显示的表情。";
                    Label empty = new Label();
                    empty.AutoSize = false;
                    empty.Font = PickerTheme.UiFont;
                    empty.ForeColor = PickerTheme.TextMuted;
                    empty.TextAlign = ContentAlignment.MiddleCenter;
                    empty.Margin = new Padding(0);
                    empty.Text = query.Length > 0 ? "没有找到相关表情\r\n试试更短的词，或切换到「全部」" : _notice.Text;
                    empty.Size = new Size(Math.Max(100, _grid.ClientSize.Width - 16), Math.Max(80, _grid.ClientSize.Height - 12));
                    _grid.Controls.Add(empty);
                }
                else
                {
                    _notice.Text = "共 " + entries.Count + " 个表情 · 第 " + (_page + 1) + "/" + pageCount + " 页";
                }
                _previousPage.Enabled = _page > 0;
                _nextPage.Enabled = _page + 1 < pageCount;
            }
            finally
            {
                _grid.ResumeLayout();
            }
            UpdateCategoryButtons();
            RefreshSelection();
        }

        private void ResizeEmptyState()
        {
            if (_grid != null && _tiles.Count == 0 && _grid.Controls.Count == 1)
                _grid.Controls[0].Size = new Size(Math.Max(100, _grid.ClientSize.Width - 16), Math.Max(80, _grid.ClientSize.Height - 12));
        }

        protected override void ScaleControl(SizeF factor, BoundsSpecified specified)
        {
            _uiScale *= factor.Width;
            base.ScaleControl(factor, specified);
        }

        private Image LoadPreview(CatalogEntry entry)
        {
            return PickerAssets.LoadImage(_dataRoot, entry.Id);
        }

        private void UpdateCategoryButtons()
        {
            foreach (Control control in _categories.Controls)
            {
                Button button = control as Button;
                if (button == null) continue;
                bool selected = String.Equals((string)button.Tag, _category, StringComparison.Ordinal);
                PickerTheme.StyleCategoryButton(button, selected);
            }
        }

        private void TileClick(object sender, EventArgs e)
        {
            EmojiTileButton tile = sender as EmojiTileButton;
            if (tile == null) return;
            _selectedIndex = _tiles.IndexOf(tile);
            RefreshSelection();
            InsertSelected();
        }

        private void TileEnter(object sender, EventArgs e)
        {
            EmojiTileButton tile = sender as EmojiTileButton;
            if (tile != null) { _selectedIndex = _tiles.IndexOf(tile); RefreshSelection(); }
        }

        private CatalogEntry SelectedEntry
        {
            get { return _selectedIndex >= 0 && _selectedIndex < _tiles.Count ? _tiles[_selectedIndex].Entry : null; }
        }

        private void InsertSelected()
        {
            CatalogEntry entry = SelectedEntry;
            if (entry == null) return;
            string reason;
            bool inserted;
            HidePanel();
            inserted = NativeInput.TryInsertUnicode(_targetWindow, _targetProcessId, entry.Sequence, out reason);
            if (inserted)
            {
                AddRecent(entry.Id);
                return;
            }
            ShowPanel();
            _notice.Text = reason.IndexOf("可能已部分输入", StringComparison.Ordinal) >= 0
                ? "输入未完成：" + reason
                : "未输入：" + reason + " 可点击“复制”后手动粘贴。";
        }

        private void AddRecent(string id)
        {
            _recentIds.Remove(id);
            _recentIds.Insert(0, id);
            if (_recentIds.Count > 36) _recentIds.RemoveAt(_recentIds.Count - 1);
        }

        private void CopySelected()
        {
            CatalogEntry entry = SelectedEntry;
            if (entry == null) return;
            try
            {
                Clipboard.SetText(entry.Sequence, TextDataFormat.UnicodeText);
                _notice.Text = "已复制 " + entry.DisplayName + "。";
            }
            catch (ExternalException)
            {
                _notice.Text = "剪贴板当前被占用；请稍后再试。";
            }
        }

        private void ReturnToNativePanel()
        {
            HidePanel();
            BeginInvoke(new MethodInvoker(delegate
            {
                string reason;
                bool opened;
                bool uncertain;
                opened = NativeInput.OpenNativePanel(_targetWindow, _targetProcessId, out reason, out uncertain);
                if (!opened)
                {
                    if (uncertain)
                    {
                        _tray.ShowBalloonTip(4000, "原生面板", reason, ToolTipIcon.Warning);
                        return;
                    }
                    ShowPanel();
                    _notice.Text = "未能打开原生面板：" + reason;
                }
            }));
        }

        private void PickerKeyDown(object sender, KeyEventArgs e)
        {
            if (e.KeyCode == Keys.Escape)
            {
                e.SuppressKeyPress = true;
                HidePanel();
                return;
            }
            if (e.KeyCode == Keys.Enter && SelectedEntry != null)
            {
                if (!_search.Focused && !_grid.ContainsFocus && ActiveControl != null) return;
                e.SuppressKeyPress = true;
                InsertSelected();
                return;
            }
            if (e.Control && e.KeyCode == Keys.C && SelectedEntry != null)
            {
                if (_search.Focused && _search.SelectionLength > 0) return;
                e.SuppressKeyPress = true;
                CopySelected();
                return;
            }
            if (e.KeyCode == Keys.PageDown && _nextPage.Enabled)
            {
                e.SuppressKeyPress = true;
                _page++;
                RebuildGrid();
                if (_tiles.Count > 0) _tiles[0].Focus();
                return;
            }
            if (e.KeyCode == Keys.PageUp && _previousPage.Enabled)
            {
                e.SuppressKeyPress = true;
                _page--;
                RebuildGrid();
                if (_tiles.Count > 0) _tiles[0].Focus();
                return;
            }
            int offset = 0;
            if (e.KeyCode == Keys.Left) offset = -1;
            else if (e.KeyCode == Keys.Right) offset = 1;
            else if (e.KeyCode == Keys.Up) offset = -ColumnsPerRow();
            else if (e.KeyCode == Keys.Down) offset = ColumnsPerRow();
            if (_search.Focused && (e.KeyCode == Keys.Left || e.KeyCode == Keys.Right)) return;
            if (offset != 0 && _tiles.Count > 0)
            {
                e.SuppressKeyPress = true;
                int next = _selectedIndex + offset;
                if (next >= _tiles.Count && _nextPage.Enabled)
                {
                    _page++;
                    RebuildGrid();
                }
                else if (next < 0 && _previousPage.Enabled)
                {
                    _page--;
                    RebuildGrid();
                    _selectedIndex = _tiles.Count - 1;
                }
                else _selectedIndex = Math.Max(0, Math.Min(_tiles.Count - 1, next));
                if (_selectedIndex >= 0) _tiles[_selectedIndex].Focus();
                RefreshSelection();
            }
        }

        private int ColumnsPerRow()
        {
            if (_tiles.Count == 0) return 1;
            int firstTop = _tiles[0].Top;
            int columns = 1;
            while (columns < _tiles.Count && _tiles[columns].Top == firstTop) columns++;
            return columns;
        }

        private void UpdateCopyStyle()
        {
            if (_copyStyleKnown && _copyStyleEnabled == _copy.Enabled) return;
            _copyStyleKnown = true;
            _copyStyleEnabled = _copy.Enabled;
            PickerTheme.StylePrimaryButton(_copy, _copy.Enabled);
        }

        private void RefreshSelection()
        {
            if (!_controlsInitialized || _copy == null || _native == null || _details == null || _grid == null) return;
            for (int i = 0; i < _tiles.Count; i++) _tiles[i].Selected = i == _selectedIndex;
            CatalogEntry entry = SelectedEntry;
            _copy.Enabled = entry != null;
            UpdateCopyStyle();
            _native.Enabled = _targetWindow != IntPtr.Zero;
            if (entry == null)
            {
                _details.Text = "方向键选择 · Enter 输入";
            }
            else
            {
                EmojiTileButton tile = _tiles[_selectedIndex];
                string source = PreviewSourceLabel(entry.PreviewKind);
                _details.Text = "已选择：" + entry.DisplayName;
                string description = entry.CodePoints + "  ·  图案来源：" + source +
                    (tile.HasPngPreview ? "。目标字体缺字时可能显示为方框。" : "。此项预览暂缺，已使用当前字体显示。");
                _toolTip.SetToolTip(_details, entry.DisplayName + "\r\n" + description);
                _details.AccessibleDescription = description;
            }
            if (entry == null) { _toolTip.SetToolTip(_details, null); _details.AccessibleDescription = String.Empty; }
            if (entry != null && _grid.VerticalScroll.Visible) _grid.ScrollControlIntoView(_tiles[_selectedIndex]);
        }

        private static string PreviewSourceLabel(string previewKind)
        {
            if (String.Equals(previewKind, "apple", StringComparison.OrdinalIgnoreCase)) return "Apple Emoji";
            if (String.Equals(previewKind, "noto", StringComparison.OrdinalIgnoreCase)) return "Noto Color Emoji";
            return String.IsNullOrEmpty(previewKind) ? "未知" : previewKind;
        }

        private NotifyIcon CreateTrayIcon()
        {
            ContextMenuStrip menu = new ContextMenuStrip();
            ToolStripMenuItem show = new ToolStripMenuItem("打开 Emoji 面板");
            show.Click += delegate { QueueShow(NativeInput.CaptureForegroundWindow()); };
            ToolStripMenuItem native = new ToolStripMenuItem("返回原生面板");
            native.Click += delegate { ReturnToNativePanel(); };
            ToolStripMenuItem startup = new ToolStripMenuItem("登录时自动启动");
            bool startupBusy = false;
            menu.Opening += delegate { if (!startupBusy) startup.Checked = Lifecycle.IsEnabled(); };
            startup.Click += delegate
            {
                if (startupBusy) return;
                bool enabled = !Lifecycle.IsEnabled();
                startupBusy = true;
                startup.Enabled = false;
                ThreadPool.QueueUserWorkItem(delegate
                {
                    ControllerResult result = Lifecycle.ConfigureStartup(enabled);
                    if (IsDisposed || !IsHandleCreated) return;
                    try
                    {
                        BeginInvoke(new MethodInvoker(delegate
                        {
                            startupBusy = false;
                            startup.Enabled = true;
                            startup.Checked = Lifecycle.IsEnabled();
                            _notice.Text = result.Success
                                ? (enabled ? "已开启登录时自动启动" : "已取消登录时自动启动")
                                : result.Message;
                            if (!result.Success) _tray.ShowBalloonTip(4000, "自动启动", result.Message, ToolTipIcon.Warning);
                        }));
                    }
                    catch (InvalidOperationException) { }
                });
            };
            ToolStripMenuItem exit = new ToolStripMenuItem("退出");
            exit.Click += delegate { _exitRequested = true; Close(); };
            menu.Items.Add(show);
            menu.Items.Add(startup);
            menu.Items.Add(native);
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add(exit);
            NotifyIcon tray = new NotifyIcon();
            tray.Text = "Emoji 面板（按 Win+. 呼出）";
            tray.Icon = Icon;
            tray.Visible = true;
            tray.ContextMenuStrip = menu;
            tray.DoubleClick += delegate { QueueShow(NativeInput.CaptureForegroundWindow()); };
            return tray;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                if (_releaseTimer != null) _releaseTimer.Dispose();
                if (_stopTimer != null) _stopTimer.Dispose();
                if (_showTimer != null) _showTimer.Dispose();
                if (_toolTip != null) _toolTip.Dispose();
                if (_tray != null)
                {
                    _tray.Visible = false;
                    if (_tray.ContextMenuStrip != null) _tray.ContextMenuStrip.Dispose();
                    _tray.Dispose();
                }
                if (_showEvent != null) _showEvent.Dispose();
            }
            base.Dispose(disposing);
        }

        private void FormClosingHandler(object sender, FormClosingEventArgs e)
        {
            if (!_exitRequested && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                HidePanel();
                return;
            }
            _releaseTimer.Stop();
            _stopTimer.Stop();
            _showTimer.Stop();
            _tray.Visible = false;
        }
    }

    internal static class TextBoxCompatibilityExtensions
    {
        // PlaceholderText was introduced after the .NET Framework WinForms target.  A cue banner has no effect on search semantics.
        internal static void PlaceholderTextCompat(this TextBox textBox, string value)
        {
            NativeInput.SetCueBanner(textBox.Handle, value);
        }
    }
}
