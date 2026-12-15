using System;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using Forms = System.Windows.Forms;
using Drawing = System.Drawing;

namespace AesPicker
{
    internal static class Placement
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct GuiInfo
        {
            internal int size, flags;
            internal IntPtr active, focus, capture, menu, move, caret;
            internal int left, top, right, bottom;
        }
        [DllImport("user32.dll")] private static extern bool GetGUIThreadInfo(uint thread, ref GuiInfo info);
        [DllImport("user32.dll")] private static extern bool ClientToScreen(IntPtr window, ref Drawing.Point point);
        [DllImport("user32.dll")] private static extern IntPtr MonitorFromPoint(Drawing.Point point, uint mode);
        [DllImport("shcore.dll")] private static extern int GetDpiForMonitor(IntPtr monitor, int type, out uint x, out uint y);
        [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr window, IntPtr sibling, int x, int y, int cx, int cy, uint flags);

        internal static void NearCaret(Window window, IntPtr target)
        {
            uint pid;
            var point = Forms.Cursor.Position;
            var info = new GuiInfo { size = Marshal.SizeOf(typeof(GuiInfo)) };
            if (target != IntPtr.Zero && GetGUIThreadInfo(PickerNativeMethods.GetWindowThreadProcessId(target, out pid), ref info)
                && info.caret != IntPtr.Zero && info.bottom > info.top)
            {
                var anchor = new Drawing.Point(info.left, info.bottom);
                if (ClientToScreen(info.caret, ref anchor) && Forms.Screen.FromHandle(target).Bounds.Contains(anchor)) point = anchor;
            }
            var screen = Forms.Screen.FromPoint(point).WorkingArea;
            uint dx, dy;
            if (GetDpiForMonitor(MonitorFromPoint(point, 2), 0, out dx, out dy) != 0) dx = dy = 96;
            double scale = dx / 96.0;
            int margin = (int)(8 * scale);
            int width = Math.Min((int)Math.Ceiling(window.Width * scale), screen.Width - 2 * margin);
            int height = Math.Min((int)Math.Ceiling(window.Height * scale), screen.Height - 2 * margin);
            int x = Math.Max(screen.Left + margin, Math.Min(point.X, screen.Right - width - margin));
            int y = point.Y + margin;
            if (y + height + margin > screen.Bottom) y = point.Y - height - 4 * margin;
            y = Math.Max(screen.Top + margin, Math.Min(y, screen.Bottom - height - margin));
            SetWindowPos(new WindowInteropHelper(window).EnsureHandle(), IntPtr.Zero, x, y, width, height, 0x14);
        }
    }
}
