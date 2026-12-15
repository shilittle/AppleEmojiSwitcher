// 托盘菜单：与界面同套配色，圆角悬停项，支持明暗。
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace AppleEmoji.UI
{
    internal static class Tray
    {
        internal static ContextMenuStrip Create(bool dark, ToolStripItem[] items)
        {
            TrayPalette palette = new TrayPalette(dark);
            TrayRenderer renderer = new TrayRenderer(palette);
            ContextMenuStrip menu = new ContextMenuStrip();
            menu.Renderer = renderer;
            menu.Font = new Font("Microsoft YaHei UI", 9F, FontStyle.Regular, GraphicsUnit.Point);
            menu.BackColor = palette.Surface;
            menu.ForeColor = palette.Text;
            menu.Padding = new Padding(5, 4, 5, 4);
            menu.ShowImageMargin = false;
            menu.ShowCheckMargin = false;
            if (items != null)
            {
                menu.Items.AddRange(items);
            }
            ApplyItemStyle(menu.Items, palette, menu.Font);
            return menu;
        }

        private static void ApplyItemStyle(ToolStripItemCollection items, TrayPalette palette, Font font)
        {
            foreach (ToolStripItem item in items)
            {
                item.Font = font;
                item.ForeColor = item.Enabled ? palette.Text : palette.TextFaint;
                item.Padding = new Padding(6, 4, 6, 4);
                ToolStripMenuItem menuItem = item as ToolStripMenuItem;
                ToolStripDropDownMenu dropDown = menuItem == null ? null : menuItem.DropDown as ToolStripDropDownMenu;
                if (dropDown != null)
                {
                    dropDown.Renderer = new TrayRenderer(palette);
                    dropDown.BackColor = palette.Surface;
                    dropDown.ForeColor = palette.Text;
                    dropDown.ShowImageMargin = false;
                    ApplyItemStyle(dropDown.Items, palette, font);
                }
            }
        }
    }

    internal sealed class TrayPalette
    {
        private readonly bool _dark;

        internal TrayPalette(bool dark)
        {
            _dark = dark;
        }

        internal Color Surface { get { return _dark ? Color.FromArgb(43, 41, 37) : Color.White; } }
        internal Color Text { get { return _dark ? Color.FromArgb(241, 238, 233) : Color.FromArgb(38, 35, 30); } }
        internal Color TextFaint { get { return _dark ? Color.FromArgb(140, 134, 125) : Color.FromArgb(152, 145, 134); } }
        internal Color Border { get { return _dark ? Color.FromArgb(69, 65, 58) : Color.FromArgb(225, 221, 213); } }
        internal Color Hover { get { return _dark ? Color.FromArgb(74, 61, 27) : Color.FromArgb(252, 239, 200); } }
        internal Color AccentText { get { return _dark ? Color.FromArgb(46, 37, 4) : Color.FromArgb(51, 40, 10); } }
    }

    internal sealed class TrayRenderer : ToolStripProfessionalRenderer
    {
        private readonly TrayPalette _palette;

        internal TrayRenderer(TrayPalette palette)
            : base(new TrayColorTable(palette))
        {
            _palette = palette;
            RoundedEdges = false;
        }

        protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e)
        {
            using (SolidBrush brush = new SolidBrush(_palette.Surface))
            {
                e.Graphics.FillRectangle(brush, e.AffectedBounds);
            }
        }

        protected override void OnRenderToolStripBorder(ToolStripRenderEventArgs e)
        {
            using (Pen pen = new Pen(_palette.Border))
            {
                e.Graphics.DrawRectangle(pen, 0, 0, e.ToolStrip.Width - 1, e.ToolStrip.Height - 1);
            }
        }

        protected override void OnRenderMenuItemBackground(ToolStripItemRenderEventArgs e)
        {
            if (e.Item.Selected && e.Item.Enabled)
            {
                Rectangle rect = new Rectangle(3, 1, Math.Max(e.Item.Width - 6, 4), e.Item.Height - 2);
                e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
                using (GraphicsPath path = Round(rect, 6))
                using (SolidBrush brush = new SolidBrush(_palette.Hover))
                {
                    e.Graphics.FillPath(brush, path);
                }
            }
        }

        protected override void OnRenderSeparator(ToolStripSeparatorRenderEventArgs e)
        {
            int y = e.Item.Height / 2;
            using (Pen pen = new Pen(_palette.Border))
            {
                e.Graphics.DrawLine(pen, 9, y, e.Item.Width - 9, y);
            }
        }

        protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e)
        {
            e.TextColor = e.Item.Enabled ? _palette.Text : _palette.TextFaint;
            base.OnRenderItemText(e);
        }

        protected override void OnRenderArrow(ToolStripArrowRenderEventArgs e)
        {
            e.ArrowColor = _palette.TextFaint;
            base.OnRenderArrow(e);
        }

        private static GraphicsPath Round(Rectangle bounds, int radius)
        {
            int diameter = radius * 2;
            GraphicsPath path = new GraphicsPath();
            path.AddArc(bounds.Left, bounds.Top, diameter, diameter, 180, 90);
            path.AddArc(bounds.Right - diameter, bounds.Top, diameter, diameter, 270, 90);
            path.AddArc(bounds.Right - diameter, bounds.Bottom - diameter, diameter, diameter, 0, 90);
            path.AddArc(bounds.Left, bounds.Bottom - diameter, diameter, diameter, 90, 90);
            path.CloseFigure();
            return path;
        }
    }

    internal sealed class TrayColorTable : ProfessionalColorTable
    {
        private readonly TrayPalette _palette;

        internal TrayColorTable(TrayPalette palette)
        {
            _palette = palette;
        }

        public override Color MenuBorder { get { return _palette.Border; } }
        public override Color MenuItemBorder { get { return _palette.Hover; } }
        public override Color MenuItemSelected { get { return _palette.Hover; } }
        public override Color MenuItemSelectedGradientBegin { get { return _palette.Hover; } }
        public override Color MenuItemSelectedGradientEnd { get { return _palette.Hover; } }
        public override Color MenuItemPressedGradientBegin { get { return _palette.Hover; } }
        public override Color MenuItemPressedGradientEnd { get { return _palette.Hover; } }
        public override Color ToolStripDropDownBackground { get { return _palette.Surface; } }
        public override Color ImageMarginGradientBegin { get { return _palette.Surface; } }
        public override Color ImageMarginGradientMiddle { get { return _palette.Surface; } }
        public override Color ImageMarginGradientEnd { get { return _palette.Surface; } }
        public override Color SeparatorDark { get { return _palette.Border; } }
        public override Color SeparatorLight { get { return _palette.Border; } }
    }
}
