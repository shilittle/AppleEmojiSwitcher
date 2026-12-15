using System;
using System.IO;
using System.Reflection;
using System.Threading;
using System.Windows;
using AppleEmoji.UI;

[assembly: AssemblyTitle("Apple Emoji Switcher")]
[assembly: AssemblyProduct("Apple Emoji Switcher")]
[assembly: AssemblyDescription("Windows 表情字体与输入面板")]

namespace AppleEmoji
{
    internal static class Program
    {
        [STAThread]
        private static int Main()
        {
            try
            {
                bool created;
                using (var activate = new EventWaitHandle(false, EventResetMode.AutoReset,
                           @"Local\AppleEmojiSwitcher.Desktop." + System.Security.Principal.WindowsIdentity.GetCurrent().User.Value, out created))
                {
                    if (!created) { activate.Set(); return 0; }
                    var app = new Application();
                    var main = new Manager(Desktop.LoadWindow("Main"));
                    main.Connect();
                    var listener = ThreadPool.RegisterWaitForSingleObject(activate, (state, timeout) =>
                        app.Dispatcher.BeginInvoke(new Action(() =>
                        {
                            if (main.Window.WindowState == WindowState.Minimized) main.Window.WindowState = WindowState.Normal;
                            main.Window.Activate();
                        })), null, Timeout.Infinite, false);
                    try { return app.Run(main.Window); }
                    finally { listener.Unregister(null); }
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show(ex.GetBaseException().Message, "Apple Emoji Switcher 无法运行", MessageBoxButton.OK, MessageBoxImage.Error);
                return 1;
            }
        }
    }
}
