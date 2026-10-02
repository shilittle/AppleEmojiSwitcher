using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace AesPicker
{
    // Kimi's UI design: warm paper neutrals, persimmon accent, compact image-first tiles.
    internal static class PickerTheme
    {
        internal static readonly Color Accent = Color.FromArgb(196, 74, 47);
        internal static readonly Color AccentHover = Color.FromArgb(166, 56, 35);
        internal static readonly Color AccentSoft = Color.FromArgb(250, 236, 232);
        internal static readonly Color AccentSoftHover = Color.FromArgb(246, 224, 218);
        internal static readonly Color Surface = Color.FromArgb(246, 244, 241);
        internal static readonly Color SurfaceRaised = Color.White;
        internal static readonly Color SurfaceMuted = Color.FromArgb(235, 232, 228);
        internal static readonly Color SurfaceMutedHover = Color.FromArgb(226, 222, 217);
        internal static readonly Color Border = Color.FromArgb(222, 217, 211);
        internal static readonly Color BorderStrong = Color.FromArgb(202, 196, 189);
        internal static readonly Color Text = Color.FromArgb(39, 37, 35);
        internal static readonly Color TextMuted = Color.FromArgb(112, 106, 100);
        internal static readonly Color TextFaint = Color.FromArgb(150, 144, 138);
        internal static readonly Font UiFont = new Font("Microsoft YaHei UI", 9F);
        internal static readonly Font SmallFont = new Font("Microsoft YaHei UI", 8.5F);
        internal static readonly Font SearchFont = new Font("Microsoft YaHei UI", 10.5F);
        internal static readonly Font TitleFont = new Font("Microsoft YaHei UI", 13F, FontStyle.Bold);

        internal static GraphicsPath RoundedRect(Rectangle bounds, int radius)
        {
            int diameter = Math.Min(radius * 2, Math.Min(bounds.Width, bounds.Height));
            GraphicsPath path = new GraphicsPath();
            if (diameter <= 0) { path.AddRectangle(bounds); return path; }
            path.AddArc(bounds.Left, bounds.Top, diameter, diameter, 180, 90);
            path.AddArc(bounds.Right - diameter, bounds.Top, diameter, diameter, 270, 90);
            path.AddArc(bounds.Right - diameter, bounds.Bottom - diameter, diameter, diameter, 0, 90);
            path.AddArc(bounds.Left, bounds.Bottom - diameter, diameter, diameter, 90, 90);
            path.CloseFigure();
            return path;
        }

        internal static void StyleCategoryButton(Button button, bool selected)
        {
            CategoryPillButton pill = button as CategoryPillButton;
            if (pill != null) pill.IsSelected = selected;
        }

        internal static void StyleCommandButton(Button button)
        {
            button.FlatStyle = FlatStyle.Flat;
            button.BackColor = Surface;
            button.ForeColor = TextMuted;
            button.Font = SmallFont;
            button.UseMnemonic = false;
            button.FlatAppearance.BorderSize = 0;
            button.FlatAppearance.MouseOverBackColor = AccentSoft;
            button.FlatAppearance.MouseDownBackColor = AccentSoftHover;
            button.Padding = new Padding(8, 3, 8, 3);
            button.Margin = new Padding(6, 1, 0, 1);
        }

        internal static void StylePrimaryButton(Button button, bool enabled)
        {
            button.FlatStyle = FlatStyle.Flat;
            button.FlatAppearance.BorderSize = 0;
            button.UseMnemonic = false;
            button.Font = SmallFont;
            button.Padding = new Padding(12, 4, 12, 4);
            button.Margin = new Padding(10, 1, 0, 1);
            button.BackColor = enabled ? Accent : SurfaceMuted;
            button.ForeColor = enabled ? Color.White : TextFaint;
            button.FlatAppearance.MouseOverBackColor = enabled ? AccentHover : SurfaceMuted;
            button.FlatAppearance.MouseDownBackColor = enabled ? AccentHover : SurfaceMuted;
        }
    }

    internal sealed class SearchBoxPanel : Panel
    {
        internal SearchBoxPanel() { BackColor = PickerTheme.Surface; DoubleBuffered = true; }
        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle bounds = new Rectangle(0, 0, Width - 1, Height - 1);
            if (bounds.Width <= 0 || bounds.Height <= 0) return;
            using (GraphicsPath path = PickerTheme.RoundedRect(bounds, 10))
            using (SolidBrush fill = new SolidBrush(PickerTheme.SurfaceRaised))
            using (Pen border = new Pen(ContainsFocus ? PickerTheme.Accent : PickerTheme.Border))
            {
                e.Graphics.FillPath(fill, path);
                e.Graphics.DrawPath(border, path);
            }
        }
    }

    internal sealed class CategoryPillButton : Button
    {
        private bool _hover, _pressed, _selected;
        internal CategoryPillButton()
        {
            AutoSize = true;
            AutoSizeMode = AutoSizeMode.GrowAndShrink;
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            BackColor = PickerTheme.Surface;
            ForeColor = PickerTheme.Text;
            Font = PickerTheme.SmallFont;
            Padding = new Padding(12, 5, 12, 5);
            UseMnemonic = false;
            Cursor = Cursors.Hand;
            DoubleBuffered = true;
        }
        internal bool IsSelected
        {
            get { return _selected; }
            set { if (_selected != value) { _selected = value; Invalidate(); } }
        }
        protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { _hover = _pressed = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) { _pressed = true; Invalidate(); base.OnMouseDown(e); }
        protected override void OnMouseUp(MouseEventArgs e) { _pressed = false; Invalidate(); base.OnMouseUp(e); }
        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle bounds = new Rectangle(0, 0, Width - 1, Height - 1);
            if (bounds.Width <= 0 || bounds.Height <= 0) return;
            Color fill = !Enabled ? PickerTheme.SurfaceMuted : _selected ? (_pressed ? PickerTheme.AccentHover : PickerTheme.Accent)
                : _pressed ? PickerTheme.AccentSoftHover : _hover ? PickerTheme.SurfaceMutedHover : PickerTheme.SurfaceMuted;
            Color edge = _selected ? fill : (_pressed || _hover) ? PickerTheme.BorderStrong : PickerTheme.Border;
            Color text = !Enabled ? PickerTheme.TextFaint : _selected ? Color.White : PickerTheme.Text;
            using (GraphicsPath path = PickerTheme.RoundedRect(bounds, Math.Max(8, bounds.Height / 2)))
            using (SolidBrush brush = new SolidBrush(fill))
            using (Pen pen = new Pen(edge))
            {
                e.Graphics.FillPath(brush, path);
                e.Graphics.DrawPath(pen, path);
            }
            TextRenderer.DrawText(e.Graphics, Text, Font, ClientRectangle, text,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding);
            if (Focused && ShowFocusCues) ControlPaint.DrawFocusRectangle(e.Graphics, Rectangle.Inflate(bounds, -4, -4));
        }
    }

    internal sealed class EmojiTileButton : Button
    {
        private static readonly Font SequenceFont = new Font("Segoe UI Emoji", 22F);
        private readonly Image _preview;
        private bool _selected, _hover, _pressed;
        internal EmojiTileButton(CatalogEntry entry, Image preview)
        {
            Entry = entry;
            _preview = preview;
            Size = new Size(52, 52);
            Margin = new Padding(4);
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            UseVisualStyleBackColor = false;
            BackColor = PickerTheme.Surface;
            ForeColor = PickerTheme.Text;
            UseMnemonic = false;
            Cursor = Cursors.Hand;
            DoubleBuffered = true;
            AccessibleName = entry.DisplayName;
        }
        internal CatalogEntry Entry { get; private set; }
        internal bool HasPngPreview { get { return _preview != null; } }
        internal bool Selected
        {
            get { return _selected; }
            set { if (_selected != value) { _selected = value; Invalidate(); } }
        }
        protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { _hover = _pressed = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) { _pressed = true; Invalidate(); base.OnMouseDown(e); }
        protected override void OnMouseUp(MouseEventArgs e) { _pressed = false; Invalidate(); base.OnMouseUp(e); }
        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Color fill = _selected ? (_pressed ? PickerTheme.AccentSoftHover : PickerTheme.AccentSoft)
                : _pressed ? PickerTheme.AccentSoftHover : PickerTheme.SurfaceRaised;
            Color edge = _selected ? PickerTheme.Accent : (_hover || _pressed) ? PickerTheme.BorderStrong : PickerTheme.Border;
            int edgeWidth = _selected ? 2 : 1;
            int inset = _selected ? 1 : 0;
            Rectangle bounds = new Rectangle(inset, inset, Width - 1 - inset * 2, Height - 1 - inset * 2);
            if (bounds.Width <= 0 || bounds.Height <= 0) return;
            using (GraphicsPath path = PickerTheme.RoundedRect(bounds, 12))
            using (SolidBrush brush = new SolidBrush(fill))
            using (Pen pen = new Pen(edge, edgeWidth))
            {
                e.Graphics.FillPath(brush, path);
                e.Graphics.DrawPath(pen, path);
            }
            if (_preview != null)
            {
                int box = Math.Max(20, (int)Math.Round(Math.Min(ClientSize.Width, ClientSize.Height) * (36F / 52F)));
                float scale = Math.Min(box / (float)_preview.Width, box / (float)_preview.Height);
                int width = Math.Max(1, (int)Math.Round(_preview.Width * scale));
                int height = Math.Max(1, (int)Math.Round(_preview.Height * scale));
                Rectangle dest = new Rectangle((ClientSize.Width - width) / 2, (ClientSize.Height - height) / 2, width, height);
                e.Graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
                e.Graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
                e.Graphics.DrawImage(_preview, dest);
            }
            else
            {
                using (StringFormat format = new StringFormat())
                using (SolidBrush brush = new SolidBrush(PickerTheme.Text))
                {
                    format.Alignment = StringAlignment.Center;
                    format.LineAlignment = StringAlignment.Center;
                    format.FormatFlags = StringFormatFlags.NoWrap;
                    e.Graphics.DrawString(Entry.Sequence, SequenceFont, brush, ClientRectangle, format);
                }
            }
        }
        protected override void Dispose(bool disposing)
        {
            if (disposing && _preview != null) _preview.Dispose();
            base.Dispose(disposing);
        }
    }
}
