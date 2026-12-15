using System;

namespace AesPicker
{
    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            string command = "status";
            bool json = false;
            bool background = false;
            bool managedLaunch = false;
            bool explicitCommand = false;
            int cleanupParentProcessId = 0;
            string cleanupToken = null;
            int i;

            if (args != null && args.Length > 0 && !args[0].StartsWith("--", StringComparison.Ordinal))
            {
                command = args[0].ToLowerInvariant();
                explicitCommand = true;
                i = 1;
            }
            else
            {
                i = 0;
            }
            // Detect JSON mode first so an invalid option still produces a
            // machine response when the caller puts --json after it.
            json = args != null && Array.Exists(args, arg => string.Equals(arg, "--json", StringComparison.OrdinalIgnoreCase));

            for (; args != null && i < args.Length; i++)
            {
                if (string.Equals(args[i], "--json", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                else if (string.Equals(args[i], "--background", StringComparison.OrdinalIgnoreCase))
                {
                    background = true;
                }
                else if (string.Equals(args[i], "--managed-launch", StringComparison.OrdinalIgnoreCase) && !json && (command == "run" || command == "show"))
                {
                    managedLaunch = true;
                }
                else if (string.Equals(command, "cleanup", StringComparison.OrdinalIgnoreCase) && string.Equals(args[i], "--cleanup-parent", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    i++;
                    if (!int.TryParse(args[i], out cleanupParentProcessId) || cleanupParentProcessId <= 0)
                    {
                        return WriteFailure(command, json, "invalid_argument", "清理进程参数无效。 ");
                    }
                }
                else if (string.Equals(command, "cleanup", StringComparison.OrdinalIgnoreCase) && string.Equals(args[i], "--cleanup-token", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    cleanupToken = args[++i];
                }
                else
                {
                    return WriteFailure(command, json, "invalid_argument", "不支持的参数：" + args[i]);
                }
            }

            // A resource-backed release is a panel application when launched
            // by double-click.  Keep the legacy implicit status behavior for
            // a redirected "--json" invocation, while explicit commands keep
            // their existing machine protocol.
            if (!explicitCommand && !json)
            {
                return RunPanel(true, false, false);
            }

            if (!json && (command == "run" || command == "show"))
            {
                return RunPanel(command == "show", background, managedLaunch);
            }
            if (command == "cleanup")
            {
                ControllerResult cleanup = Lifecycle.CleanupAfterParentExit(cleanupParentProcessId, cleanupToken);
                if (json) { Console.Out.WriteLine(cleanup.ToJson()); }
                return cleanup.Success ? 0 : 1;
            }

            ControllerResult result;
            switch (command)
            {
                case "run":
                case "show":
                case "start":
                    result = Lifecycle.StartSession(command);
                    break;
                case "stop":
                    result = Lifecycle.Stop();
                    break;
                case "startup-on":
                case "startup-off":
                    result = Lifecycle.ConfigureStartup(command == "startup-on");
                    result.Command = command;
                    break;
                case "upgrade":
                    result = Lifecycle.Upgrade();
                    break;
                case "enable":
                    result = Lifecycle.Enable();
                    break;
                case "disable":
                    result = Lifecycle.Disable();
                    break;
                case "status":
                    result = Lifecycle.Status();
                    break;
                case "uninstall":
                    result = Lifecycle.Uninstall();
                    break;
                default:
                    return WriteFailure(command, json, "invalid_command",
                        "支持的命令：show、run、start、stop、startup-on、startup-off、upgrade、enable、disable、status、uninstall。");
            }

            if (json)
            {
                Console.Out.WriteLine(result.ToJson());
            }
            else
            {
                if (result.Success)
                {
                    Console.Out.WriteLine(result.Message);
                }
                else
                {
                    Console.Error.WriteLine(result.Message + "（" + result.FailureReason + "）");
                }
            }
            return result.Success ? 0 : 1;
        }

        private static int RunPanel(bool showImmediately, bool background, bool managedLaunch)
        {
            try
            {
                if (background)
                {
                    Lifecycle.HideConsoleWindow();
                }

                PanelRuntime runtime = Lifecycle.TryAcquireRuntime(managedLaunch);
                if (runtime == null)
                {
                    if (showImmediately) Lifecycle.ShowExistingPanel();
                    return 0;
                }

                using (runtime)
                {
                    PanelApplication.Run(Lifecycle.GetInstalledDataRootOrCurrent(), runtime.StopEvent, runtime.ReadyEvent, showImmediately);
                }
                return 0;
            }
            catch (Exception ex)
            {
                if (!background)
                {
                    if (showImmediately)
                    {
                        System.Windows.Forms.MessageBox.Show("面板无法启动：" + ex.Message, "Apple Emoji Switcher", System.Windows.Forms.MessageBoxButtons.OK, System.Windows.Forms.MessageBoxIcon.Error);
                    }
                    else
                    {
                        Console.Error.WriteLine("面板后台启动失败：" + ex.Message);
                    }
                }
                else
                {
                    Lifecycle.WriteStartupFailureLog(ex);
                }
                return 1;
            }
        }

        private static int WriteFailure(string command, bool json, string reason, string message)
        {
            if (json)
            {
                Console.Out.WriteLine(Lifecycle.Failure(command, new LifecycleException(reason, message)).ToJson());
            }
            else
            {
                Console.Error.WriteLine(message);
            }
            return 1;
        }
    }
}
