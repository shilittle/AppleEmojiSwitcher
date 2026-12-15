using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using AppleEmoji;
using AppleEmoji.UI;
using AesPicker;
using Shortcut = AesPicker.KeyboardInterceptor.Shortcut;

internal static class UiTests
{
    static string output;
    static void Check(bool value, string message) { if (!value) throw new InvalidOperationException(message); }
    static void Flush(Window win)
    {
        win.UpdateLayout();
        win.Dispatcher.Invoke(DispatcherPriority.ApplicationIdle, new Action(() => { }));
    }

    static void Capture(Window win, string name, double scale = 1)
    {
        Flush(win);
        var element = (FrameworkElement)win.Content;
        var target = new RenderTargetBitmap((int)Math.Ceiling((element.ActualWidth + element.Margin.Left + element.Margin.Right) * scale),
            (int)Math.Ceiling((element.ActualHeight + element.Margin.Top + element.Margin.Bottom) * scale), scale * 96, scale * 96, PixelFormats.Pbgra32);
        target.Render(element);
        Check(target.PixelWidth > 0 && target.PixelHeight > 0, "Empty render");
        if (String.IsNullOrEmpty(output) || name == null) return;
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(target));
        using (var f = File.Create(Path.Combine(output, name + ".png"))) encoder.Save(f);
    }

    static void AssertVisible(Window w, string name)
    {
        var c = (FrameworkElement)w.FindName(name);
        Check(c.IsVisible && c.ActualWidth > 0 && c.ActualHeight > 0, name + " invisible");
        c.BringIntoView();
        Flush(w);
        var point = c.TranslatePoint(new Point(), (UIElement)w.Content);
        var host = (FrameworkElement)w.Content;
        Check(point.X >= -1 && point.Y >= -1 && point.X + c.ActualWidth <= host.ActualWidth + 1 &&
            point.Y + c.ActualHeight <= host.ActualHeight + 1, name + " out of frame " + point);
    }

    static void MainWindow()
    {
        var w = Desktop.LoadWindow("Main");
        var manager = new Manager(w);
        w.ShowActivated = false;
        w.ShowInTaskbar = false;
        w.WindowStartupLocation = WindowStartupLocation.Manual;
        w.Left = -12000;
        w.Show();
        Desktop.ApplyTheme(new Preferences { Theme = 1 });
        var state = new FontState { Status = "Installed", VerificationPassed = true, BackupValid = true,
            CanRestore = true, InstallationMode = "Built", DisplayStatus = "passed", Build = 22631 };
        manager.ShowState(state);
        Capture(w, "main-2.0.0", 1.5);
        AssertVisible(w, "PrimaryButton");
        Check(((Button)w.FindName("PrimaryButton")).Content.ToString().Contains("Windows"), "Restore missing");
        Check(!((Button)w.FindName("RestartButton")).IsVisible, "Unnecessary restart");
        Check(Preview.Parse("👩🏽‍💻 🇨🇳 ❤️ #️⃣").Count == 4, "Preview split a compound sequence");
        ((TextBox)w.FindName("SampleInput")).Text = "👩🏽‍💻 🇨🇳 ❤️ #️⃣";
        Check(((ItemsControl)w.FindName("InputSamples")).Items.Count == 4, "Custom images missing");
        var tabs = (TabControl)w.Content;
        w.Width = w.MinWidth;
        w.Height = w.MinHeight;
        manager.ShowState(new FontState { Status = "PendingRestore", CanCancel = true, RestartRequired = true, BackupValid = true });
        ((TextBlock)w.FindName("Notice")).Text = new string('测', 300);
        Flush(w);
        AssertVisible(w, "RestartButton");
        AssertVisible(w, "PrimaryButton");
        manager.ShowState(new FontState { Status = "NoTrustedOriginalBackup", NeedsConfirmation = true, CanApply = true });
        Check(((Button)w.FindName("PrimaryButton")).IsEnabled, "Confirmation flow blocked");
        Desktop.ApplyTheme(new Preferences { Theme = 2 });
        foreach (var scale in new double[] { 1, 1.25, 1.5, 2 }) Capture(w, scale == 1 ? "main-dark" : null, scale);
        tabs.SelectedIndex = 1;
        Flush(w);
        AssertVisible(w, "OpenPanelButton");
        AssertVisible(w, "ClearRecentButton");
        Capture(w, "main-settings");
        tabs.SelectedIndex = 2;
        Flush(w);
        AssertVisible(w, "ThemeChoice");
        AssertVisible(w, "ReportButton");
        Capture(w, "main-details");
        w.Close();
        Console.WriteLine("PASS WPF desktop: default/minimum, installed/pending/no-backup, navigation, themes, preview sequences");
    }

    static double P95(List<double> samples)
    {
        samples.Sort();
        return samples[(int)Math.Ceiling(samples.Count * .95) - 1];
    }

    static void Panel()
    {
        int held = 0;
        int dot = KeyboardInterceptor.OemMask(0xBE), semi = KeyboardInterceptor.OemMask(0xBA);
        Check(dot == 1 && semi == 2 && KeyboardInterceptor.OemMask(0x41) == 0, "Shortcut mask");
        Check(KeyboardInterceptor.HandleShortcut(ref held, dot, true, false) == Shortcut.Pass, "Plain punctuation blocked");
        Check(KeyboardInterceptor.HandleShortcut(ref held, dot, true, true) == Shortcut.Show, "Shortcut missed");
        Check(KeyboardInterceptor.HandleShortcut(ref held, dot, true, false) == Shortcut.Suppress, "Leaked repeat after Win up");
        Check(KeyboardInterceptor.HandleShortcut(ref held, semi, true, true) == Shortcut.Suppress, "Double invocation");
        Check(KeyboardInterceptor.HandleShortcut(ref held, dot, false, false) == Shortcut.Suppress && held == semi, "Key up");
        Check(KeyboardInterceptor.HandleShortcut(ref held, semi, false, false) == Shortcut.Suppress && held == 0, "Keys held");
        Check(KeyboardInterceptor.HandleShortcut(ref held, semi, true, true) == Shortcut.Show, "Semicolon missed");
        var w = Desktop.LoadWindow("Picker");
        var catalog = Catalog.Load(null);
        var picker = new Picker(w, catalog, null);
        Desktop.ApplyTheme(new Preferences { Theme = 1 });
        Check(picker.Model.DecodeCount == 0, "Decoded images on background start");
        Check(catalog.Entries.Count == 3963, "catalog");
        Check(catalog.Search("U+1F469 1F4BB", "全部", null).Count > 0, "AND codepoints");
        Check(catalog.Search("女 technologist", "全部", null).Count > 0, "AND mixed");
        Check(catalog.Search("裂开", "最新", null)[0].Id == "1FAEB", "latest");
        Check(catalog.Search("👍", "全部", null)[0].Sequence == "👍", "literal");
        Check(catalog.Search("U+1F602", "全部", null)[0].Id == "1F602", "codepoint priority");
        foreach (var entry in catalog.Entries)
            Check(NativeInput.FromUtf16Units(NativeInput.ToUtf16Units(entry.Sequence)) == entry.Sequence, "Unicode changed");
        w.ShowActivated = false;
        w.Left = -12000;
        w.Show();
        picker.Rebuild();
        Flush(w);
        int count = picker.Model.DecodeCount;
        Check(count > 0 && count < 240, "Initial preview count " + count);
        Capture(w, "panel-2.0.0", 1.5);
        AssertVisible(w, "CopyButton");
        AssertVisible(w, "Results");
        AssertVisible(w, "Search");
        var keep = (System.Windows.Controls.Primitives.ToggleButton)w.FindName("KeepOpenToggle");
        keep.IsChecked = true;
        Check(Preferences.Load().Continuous, "Continuous input did not persist");
        keep.IsChecked = false;
        Check(!Preferences.Load().Continuous, "Continuous input was not turned off");
        var variants = picker.Model.Variants(catalog.Search("👍", "全部", null)[0]);
        Check(variants.Count == 6, "Skin variants missing");
        var item = variants[3];
        picker.Model.Choose(item);
        picker.Model.Inserted(item);
        picker.Model.Favorite(item);
        var second = catalog.Entries[0];
        picker.Model.Inserted(second);
        var saved = new Selection(catalog, null);
        Check(saved.Find("", "收藏")[0] == item, "favorite not persisted");
        Check(saved.Find("", "全部").Contains(item) && !saved.Find("", "全部").Contains(variants[0]), "preference missing");
        saved.Inserted(item);
        picker.SetCategory("最近");
        picker.Model.ReloadRecent();
        picker.Rebuild();
        Check(picker.Cells[0].Entry == item, "recent list stale");
        picker.SetCategory("全部");
        picker.Search.Text = "xyz_no_hit";
        Flush(w);
        Check(picker.Cells.Count == 0 && ((FrameworkElement)w.FindName("EmptyState")).IsVisible, "empty search");
        Desktop.ApplyTheme(new Preferences { Theme = 2 });
        Capture(w, "panel-empty");
        picker.Search.Text = "笑";
        foreach (var scale in new double[] { 1, 1.25, 1.5, 2 }) Capture(w, scale == 1 ? "panel-dark" : null, scale);
        picker.Search.Clear();
        Flush(w);
        picker.Select(8, true);
        Check(picker.Cells[8].Selected, "selection");
        var open = new List<double>();
        var query = new List<double>();
        string[] searches = { "笑", "cat", "heart", "🇨🇳", "1F602", "快乐", "职业", "dog", "皮肤", "" };
        for (int i = 0; i < 30; i++)
        {
            picker.Hide();
            var sw = Stopwatch.StartNew();
            picker.Show();
            Flush(w);
            open.Add(sw.Elapsed.TotalMilliseconds);
            sw.Restart();
            picker.Search.Text = searches[i % searches.Length];
            Flush(w);
            query.Add(sw.Elapsed.TotalMilliseconds);
        }
        Console.WriteLine("WPF picker 30 samples: open P95={0:F1} ms search P95={1:F1} ms initial decodes={2} cache={3}",
            P95(open), P95(query), count, picker.Model.ImageCount);
        Check(P95(open) <= 150 && P95(query) <= 100 && picker.Model.ImageCount <= 192, "Performance threshold");
        picker.Hide();
        w.Close();
        PickerAssets.Dispose();
        Console.WriteLine("PASS picker UI, 3963 sequences, recents, favorites, skin tones, search, virtualization");
    }

    [STAThread]
    static int Main(string[] args)
    {
        Console.OutputEncoding = Encoding.UTF8;
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        try
        {
            if (args.Length > 1) { output = args[1]; Directory.CreateDirectory(output); }
            if (args[0] == "desktop") MainWindow(); else Panel();
            return 0;
        }
        catch (Exception ex) { Console.Error.WriteLine(ex); return 1; }
        finally { app.Shutdown(); }
    }
}
