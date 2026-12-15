using System;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows;
using System.Windows.Markup;
using System.Windows.Media.Imaging;
using System.Web.Script.Serialization;
using Microsoft.Win32;

namespace AppleEmoji.UI
{
    internal sealed class Preferences
    {
        internal static readonly string Root = Path.Combine(Environment.GetEnvironmentVariable("LOCALAPPDATA"), "AppleEmojiSwitcher");
        internal static readonly string SettingsPath = Path.Combine(Root, "preferences.json");
        internal static readonly string RecentPath = Path.Combine(Root, "recent.txt");

        public bool Period { get; set; }
        public bool Semicolon { get; set; }
        public bool Continuous { get; set; }
        public int Theme { get; set; }

        public Preferences() { Period = Semicolon = true; }

        internal bool IsDark
        {
            get
            {
                if (Theme != 0) return Theme == 2;
                return Object.Equals(Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1), 0);
            }
        }

        internal static T Read<T>(string path) where T : new()
        {
            if (!File.Exists(path)) return new T();
            using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete))
            using (var reader = new StreamReader(stream, Encoding.UTF8))
            {
                var value = new JavaScriptSerializer().Deserialize<T>(reader.ReadToEnd());
                if (value == null) throw new InvalidDataException("设置文件内容无效 " + path);
                return value;
            }
        }

        internal static Preferences Load() { return Read<Preferences>(SettingsPath); }

        internal static void Save(string path, object value)
        {
            Directory.CreateDirectory(Root);
            string temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                File.WriteAllText(temp, new JavaScriptSerializer().Serialize(value), new UTF8Encoding(false));
                if (File.Exists(path)) File.Replace(temp, path, null);
                else File.Move(temp, path);
            }
            finally { if (File.Exists(temp)) File.Delete(temp); }
        }

        internal static void Change(Action<Preferences> update)
        {
            Preferences current = Load();
            update(current);
            Save(SettingsPath, current);
        }

        internal static FileSystemWatcher Watch(Window window, Action<Preferences> refresh)
        {
            Directory.CreateDirectory(Root);
            var watcher = new FileSystemWatcher(Root, Path.GetFileName(SettingsPath));
            Action reload = () => window.Dispatcher.BeginInvoke(new Action(() => refresh(Load())));
            watcher.Renamed += (sender, e) => reload();
            watcher.Created += (sender, e) => reload();
            watcher.Changed += (sender, e) => reload();
            watcher.EnableRaisingEvents = true;
            UserPreferenceChangedEventHandler handler = (sender, e) => reload();
            SystemEvents.UserPreferenceChanged += handler;
            window.Closed += (sender, e) => { SystemEvents.UserPreferenceChanged -= handler; watcher.Dispose(); };
            return watcher;
        }
    }

    internal static class Desktop
    {
        internal static string Resource(string name)
        {
            using (var reader = new StreamReader(Assembly.GetExecutingAssembly().GetManifestResourceStream("Aes." + name), Encoding.UTF8))
                return reader.ReadToEnd();
        }

        internal static Window LoadWindow(string name)
        {
            var theme = (ResourceDictionary)XamlReader.Parse(Resource("Theme.xaml"));
            Application.Current.Resources.MergedDictionaries.Add(theme);
            Palette.Apply(theme, Preferences.Load().IsDark);
            var window = (Window)XamlReader.Parse(Resource(name + ".xaml"));
            return window;
        }

        internal static void ApplyTheme(Preferences prefs)
        {
            Palette.Apply(Application.Current.Resources.MergedDictionaries[0], prefs.IsDark);
        }

        internal static BitmapSource Decode(byte[] png)
        {
            using (var stream = new MemoryStream(png))
            {
                var frame = BitmapFrame.Create(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
                frame.Freeze();
                return frame;
            }
        }
    }
}
