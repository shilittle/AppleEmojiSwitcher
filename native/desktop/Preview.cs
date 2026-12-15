using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Media.Imaging;
using AppleEmoji.UI;

namespace AppleEmoji
{
    internal sealed class Preview
    {
        public BitmapSource[] Windows, Apple;
        public string Note;

        private sealed class LockFile { public FontFile font { get; set; } }
        private sealed class FontFile
        {
            public string filename { get; set; }
            public string sha256 { get; set; }
            public string version { get; set; }
        }
        private static readonly FontFile source = Backend.Json<LockFile>(Desktop.Resource("Lock")).font;
        internal static string Version { get { return source.version; } }

        internal static Preview Samples()
        {
            var images = new Preview { Windows = new BitmapSource[8], Apple = new BitmapSource[8],
                Note = "示例使用 Windows 11 和 Apple 原版字体" };
            for (int i = 0; i < 8; ++i)
            {
                images.Windows[i] = Sample("Windows" + i);
                images.Apple[i] = Sample("Apple" + i);
            }
            return images;
        }

        private static BitmapSource Sample(string id)
        {
            using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("Aes." + id + ".png"))
            {
                var frame = BitmapFrame.Create(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
                frame.Freeze();
                return frame;
            }
        }

        private static readonly Lazy<HashSet<string>> emoji = new Lazy<HashSet<string>>(() =>
            new HashSet<string>(Desktop.Resource("Sequences").Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries), StringComparer.Ordinal));

        internal static List<string> Parse(string input)
        {
            var list = new List<string>();
            int length = emoji.Value.Max(x => x.Length);
            for (int offset = 0; offset < input.Length;)
            {
                if (Char.IsWhiteSpace(input[offset])) { offset++; continue; }
                string match = null;
                for (int n = Math.Min(length, input.Length - offset); n > 0; n--)
                {
                    string text = input.Substring(offset, n);
                    if (emoji.Value.Contains(text)) { match = text; offset += n; break; }
                    if (emoji.Value.Contains(text + "\ufe0f")) { match = text + "\ufe0f"; offset += n; break; }
                }
                if (match == null) throw new InvalidDataException("请输入表情符号，多个表情可直接连写。");
                list.Add(match);
                if (list.Count > 8) throw new InvalidDataException("一次最多可对比 8 个表情。");
            }
            if (list.Count == 0) throw new InvalidDataException("先在输入框中键入或粘贴表情。");
            return list;
        }

        private static string Codepoints(string text)
        {
            List<string> points = new List<string>();
            for (int i = 0; i < text.Length; i++)
            {
                points.Add(Char.ConvertToUtf32(text, i).ToString("X", CultureInfo.InvariantCulture));
                if (Char.IsHighSurrogate(text[i])) ++i;
            }
            return String.Join(" ", points);
        }

        private static readonly Lazy<ZipArchive> thumbnails = new Lazy<ZipArchive>(() =>
            new ZipArchive(Assembly.LoadFrom(Backend.PanelExe).GetManifestResourceStream("AesPicker.Assets")));

        internal static BitmapSource[] InputImages(string input)
        {
            return Parse(input).Select(sequence =>
            {
                var entry = thumbnails.Value.GetEntry("images/" + Codepoints(sequence).Replace(' ', '-') + ".png");
                using (var stream = entry.Open())
                using (var bytes = new MemoryStream())
                {
                    stream.CopyTo(bytes);
                    return Desktop.Decode(bytes.ToArray());
                }
            }).ToArray();
        }

        private sealed class RenderManifest { public RenderItem[] items { get; set; } }
        private sealed class RenderItem { public bool missing { get; set; } }

        private static BitmapSource MissingImage()
        {
            using (var bitmap = new System.Drawing.Bitmap(96, 96))
            using (var canvas = System.Drawing.Graphics.FromImage(bitmap))
            using (var font = new System.Drawing.Font("Microsoft YaHei UI", 21, System.Drawing.GraphicsUnit.Pixel))
            using (var pen = new System.Drawing.Pen(System.Drawing.Color.Gray, 2))
            using (var bytes = new MemoryStream())
            {
                pen.DashStyle = System.Drawing.Drawing2D.DashStyle.Dash;
                canvas.DrawRectangle(pen, 10, 10, 76, 76);
                canvas.DrawString("缺字", font, System.Drawing.Brushes.Gray, 24, 34);
                bitmap.Save(bytes, System.Drawing.Imaging.ImageFormat.Png);
                return Desktop.Decode(bytes.ToArray());
            }
        }

        private static async Task<BitmapSource[]> Render(string font, string dir, List<string> list)
        {
            Directory.CreateDirectory(dir);
            string tsv = Path.Combine(dir, "input.tsv");
            File.WriteAllLines(tsv, list.Select((s, i) => i + "\t" + Codepoints(s)), new UTF8Encoding(false));
            await Backend.Execute(Path.Combine(Backend.Root, "bin", "EmojiRender.exe"),
                "--font \"" + font + "\" --requests \"" + tsv + "\" --out \"" + dir + "\" --sizes 96 --preview").ConfigureAwait(false);
            var manifest = Backend.Json<RenderManifest>(File.ReadAllText(Path.Combine(dir, "render.json")));
            return list.Select((s, i) => manifest.items[i].missing ? MissingImage() : Desktop.Decode(File.ReadAllBytes(Path.Combine(dir, "images", i.ToString(), "96.png")))).ToArray();
        }

        internal static async Task<Preview> Custom(string input, FontState state)
        {
            var items = Parse(input);
            string windows = state.BackupValid ? state.BackupPath : state.Original ? state.CurrentFont : null;
            if (String.IsNullOrEmpty(windows)) throw new InvalidOperationException("没有可用于对比的 Windows 原生字体。");
            bool offline = File.Exists(Path.Combine(Backend.Root, "offline-resources.json"));
            string apple = Path.Combine(offline ? Path.Combine(Backend.Root, "resources") : Path.Combine(Preferences.Root, "cache"), "font", source.filename);
            if (!File.Exists(apple)) throw new FileNotFoundException("本机缺少 Apple 字体。离线版可直接预览自定义表情。");
            using (var file = File.OpenRead(apple))
            using (var hash = SHA256.Create())
                if (!String.Equals(BitConverter.ToString(hash.ComputeHash(file)).Replace("-", ""), source.sha256, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Apple 字体校验失败。");
            string temp = Path.Combine(Path.GetTempPath(), "AesPreview-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(temp);
            try
            {
                var a = Render(apple, Path.Combine(temp, "apple"), items);
                var w = Render(windows, Path.Combine(temp, "windows"), items);
                await Task.WhenAll(a, w).ConfigureAwait(false);
                return new Preview { Apple = a.Result, Windows = w.Result, Note = "本机 Windows 原生字体与 Apple 原版字体 · DirectWrite 实绘" };
            }
            finally { Directory.Delete(temp, true); }
        }
    }
}
