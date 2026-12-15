using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Text;

namespace AesPicker
{
    /// <summary>
    /// Reads picker data from the release resource without extracting it.
    /// Loose files remain supported for old development installations and
    /// lifecycle fixtures.  The resource and its ZIP stream are shared, but
    /// every returned image is a detached bitmap owned by its caller.
    /// </summary>
    internal static class PickerAssets
    {
        private const string ResourceName = "AesPicker.Assets";
        private const int MaxArchiveEntries = 12000;
        private const long MaxArchiveUncompressedBytes = 64L * 1024L * 1024L;
        private const long MaxCatalogBytes = 16L * 1024L * 1024L;
        private const long MaxMetadataBytes = 2L * 1024L * 1024L;
        private const long MaxImageBytes = 4L * 1024L * 1024L;
        private const int MaxDecodedDimension = 1024;
        private const long MaxDecodedPixels = 4L * 1024L * 1024L;
        private static readonly object SyncRoot = new object();
        private static readonly Encoding StrictUtf8 = new UTF8Encoding(false, true);
        private static bool _resourceChecked;
        private static bool _resourcePresent;
        private static Stream _resourceStream;
        private static ZipArchive _archive;
        private static InvalidDataException _archiveFailure;

        internal static bool IsEmbedded
        {
            get
            {
                lock (SyncRoot)
                {
                    EnsureResourceStateLocked();
                    return _resourcePresent;
                }
            }
        }

        internal static string[] ReadCatalog(string dataRoot)
        {
            lock (SyncRoot)
            {
                ZipArchive archive = GetArchiveLocked();
                if (archive != null)
                {
                    ZipArchiveEntry entry = archive.GetEntry("catalog.tsv");
                    if (entry == null) throw new InvalidDataException("嵌入资产缺少 catalog.tsv。");
                    byte[] bytes = ReadEntryLocked(entry, MaxCatalogBytes, "catalog.tsv");
                    return SplitCatalog(DecodeUtf8(bytes, "catalog.tsv"));
                }

                if (dataRoot == null) throw new ArgumentNullException("dataRoot");
                string path = Path.Combine(dataRoot, "catalog.tsv");
                return File.ReadAllLines(path, StrictUtf8);
            }
        }

        internal static byte[] ReadPng(string dataRoot, string id)
        {
            if (!IsSafeId(id)) throw new ArgumentException("无效的表情编号。", "id");
            lock (SyncRoot)
            {
                ZipArchive archive = GetArchiveLocked();
                if (archive == null) return File.ReadAllBytes(Path.Combine(dataRoot, "images", id + ".png"));
                string name = "images/" + id + ".png";
                ZipArchiveEntry entry = archive.GetEntry(name);
                if (entry == null) throw new InvalidDataException("缺少表情图片 " + id);
                return ReadEntryLocked(entry, MaxImageBytes, name);
            }
        }

        internal static Image LoadImage(string dataRoot, string id)
        {
            if (!IsSafeId(id)) throw new ArgumentException("表情 ID 含有路径字符。", "id");
            lock (SyncRoot)
            {
                ZipArchive archive = GetArchiveLocked();
                if (archive != null)
                {
                    ZipArchiveEntry entry = archive.GetEntry("images/" + id + ".png");
                    if (entry == null)
                    {
                        // An embedded resource is authoritative.  Falling
                        // back to a loose install here could display an
                        // unrelated asset after a damaged release update.
                        throw new InvalidDataException("嵌入资产缺少图像：" + id);
                    }
                    byte[] bytes = ReadEntryLocked(entry, MaxImageBytes, "images/" + id + ".png");
                    return DecodeOwnedImage(bytes, true, id);
                }

                if (dataRoot == null) throw new ArgumentNullException("dataRoot");
                string path = Path.Combine(dataRoot, "images", id + ".png");
                if (!File.Exists(path)) return null;
                try
                {
                    FileInfo info = new FileInfo(path);
                    if (info.Length <= 0 || info.Length > MaxImageBytes) return null;
                    return DecodeOwnedImage(File.ReadAllBytes(path), false, id);
                }
                catch (Exception)
                {
                    // Legacy loose previews are optional.  A missing or
                    // malformed development fixture should behave as an
                    // unavailable preview; embedded corruption remains fatal.
                    return null;
                }
            }
        }

        internal static void Dispose()
        {
            lock (SyncRoot)
            {
                ZipArchive archive = _archive;
                Stream resource = _resourceStream;
                _archive = null;
                _resourceStream = null;
                _archiveFailure = null;
                _resourcePresent = false;
                _resourceChecked = false;
                try
                {
                    if (archive != null) archive.Dispose();
                }
                finally
                {
                    // ZipArchive owns the stream when leaveOpen=false.  The
                    // fallback protects a partially constructed archive.
                    if (resource != null && archive == null) resource.Dispose();
                }
            }
        }

        private static void EnsureResourceStateLocked()
        {
            if (_resourceChecked) return;
            _resourceChecked = true;
            try
            {
                Assembly assembly = Assembly.GetExecutingAssembly();
                _resourceStream = assembly.GetManifestResourceStream(ResourceName);
                _resourcePresent = _resourceStream != null;
            }
            catch (Exception exception)
            {
                // A named resource that cannot be opened is still an
                // embedded release and must not silently fall back to disk.
                _resourcePresent = true;
                _archiveFailure = new InvalidDataException("无法打开嵌入资产。", exception);
            }
        }

        private static ZipArchive GetArchiveLocked()
        {
            EnsureResourceStateLocked();
            if (!_resourcePresent) return null;
            if (_archiveFailure != null) throw _archiveFailure;
            if (_archive != null) return _archive;
            if (_resourceStream == null)
            {
                _archiveFailure = new InvalidDataException("嵌入资产资源流为空。");
                throw _archiveFailure;
            }
            ZipArchive archive = null;
            try
            {
                archive = new ZipArchive(_resourceStream, ZipArchiveMode.Read, false);
                ValidateArchiveLocked(archive);
                _archive = archive;
                _resourceStream = null;
                return archive;
            }
            catch (Exception exception)
            {
                try
                {
                    if (archive != null) archive.Dispose();
                    else if (_resourceStream != null) _resourceStream.Dispose();
                }
                catch (Exception) { }
                _resourceStream = null;
                _archiveFailure = exception as InvalidDataException ?? new InvalidDataException("嵌入资产 ZIP 已损坏。", exception);
                throw _archiveFailure;
            }
        }

        private static void ValidateArchiveLocked(ZipArchive archive)
        {
            HashSet<string> names = new HashSet<string>(StringComparer.Ordinal);
            long total = 0;
            int count = 0;
            bool hasCatalog = false;
            foreach (ZipArchiveEntry entry in archive.Entries)
            {
                count++;
                if (count > MaxArchiveEntries) throw new InvalidDataException("嵌入资产条目数量过多。");
                string name = entry.FullName;
                if (String.IsNullOrEmpty(name) || name.EndsWith("/", StringComparison.Ordinal) || !names.Add(name))
                    throw new InvalidDataException("嵌入资产存在重复或空条目。");
                if (entry.Length < 0) throw new InvalidDataException("嵌入资产条目长度无效：" + name);

                long maximum;
                if (String.Equals(name, "catalog.tsv", StringComparison.Ordinal))
                {
                    hasCatalog = true;
                    maximum = MaxCatalogBytes;
                }
                else if (String.Equals(name, "LICENSE.txt", StringComparison.Ordinal) ||
                         String.Equals(name, "NOTO-LICENSE.txt", StringComparison.Ordinal) ||
                         String.Equals(name, "sources.json", StringComparison.Ordinal))
                {
                    maximum = MaxMetadataBytes;
                }
                else if (name.StartsWith("images/", StringComparison.Ordinal) && name.EndsWith(".png", StringComparison.Ordinal))
                {
                    string id = name.Substring("images/".Length, name.Length - "images/".Length - ".png".Length);
                    if (!IsSafeId(id)) throw new InvalidDataException("嵌入资产图像 ID 无效：" + name);
                    maximum = MaxImageBytes;
                }
                else
                {
                    throw new InvalidDataException("嵌入资产含有未知条目：" + name);
                }
                if (entry.Length > maximum || total > MaxArchiveUncompressedBytes - entry.Length)
                    throw new InvalidDataException("嵌入资产解压大小超出限制：" + name);
                total += entry.Length;
            }
            if (!hasCatalog) throw new InvalidDataException("嵌入资产缺少 catalog.tsv。");
        }

        private static byte[] ReadEntryLocked(ZipArchiveEntry entry, long maximum, string label)
        {
            if (entry.Length < 0 || entry.Length > maximum)
                throw new InvalidDataException("嵌入资产条目过大：" + label);
            using (Stream input = entry.Open())
            using (MemoryStream output = new MemoryStream((int)Math.Min(entry.Length, 65536L)))
            {
                byte[] buffer = new byte[81920];
                int read;
                long total = 0;
                while ((read = input.Read(buffer, 0, buffer.Length)) > 0)
                {
                    total += read;
                    if (total > maximum) throw new InvalidDataException("嵌入资产条目解压过大：" + label);
                    output.Write(buffer, 0, read);
                }
                if (total != entry.Length) throw new InvalidDataException("嵌入资产条目长度不一致：" + label);
                return output.ToArray();
            }
        }

        private static string[] SplitCatalog(string text)
        {
            if (text == null || text.Length == 0 || text[0] == '\uFEFF')
                throw new InvalidDataException("catalog.tsv 的 UTF-8 内容无效。");
            List<string> lines = new List<string>();
            using (StringReader reader = new StringReader(text))
            {
                string line;
                while ((line = reader.ReadLine()) != null) lines.Add(line);
            }
            return lines.ToArray();
        }

        private static string DecodeUtf8(byte[] bytes, string label)
        {
            try
            {
                string text = StrictUtf8.GetString(bytes);
                if (text.Length > 0 && text[0] == '\uFEFF') throw new InvalidDataException(label + " 不应包含 BOM。");
                return text;
            }
            catch (DecoderFallbackException exception)
            {
                throw new InvalidDataException(label + " 不是有效的 UTF-8。", exception);
            }
        }

        private static Image DecodeOwnedImage(byte[] bytes, bool embedded, string id)
        {
            try
            {
                using (MemoryStream stream = new MemoryStream(bytes, false))
                using (Image decoded = Image.FromStream(stream, true, true))
                {
                    if (decoded.Width <= 0 || decoded.Height <= 0 ||
                        decoded.Width > MaxDecodedDimension || decoded.Height > MaxDecodedDimension ||
                        (long)decoded.Width * decoded.Height > MaxDecodedPixels)
                        throw new InvalidDataException("图像尺寸超出限制：" + id);
                    Bitmap owned = null;
                    try
                    {
                        owned = new Bitmap(decoded);
                        // Accessing a pixel forces GDI+ to materialize the
                        // clone before the source stream and image close.
                        owned.GetPixel(0, 0);
                        return owned;
                    }
                    catch
                    {
                        if (owned != null) owned.Dispose();
                        throw;
                    }
                }
            }
            catch (Exception exception)
            {
                if (embedded)
                    throw exception as InvalidDataException ?? new InvalidDataException("嵌入图像已损坏：" + id, exception);
                return null;
            }
        }

        private static bool IsSafeId(string value)
        {
            if (String.IsNullOrEmpty(value) || Path.IsPathRooted(value)) return false;
            if (value == "." || value == ".." || value.EndsWith(".", StringComparison.Ordinal) || value.EndsWith(" ", StringComparison.Ordinal)) return false;
            for (int i = 0; i < value.Length; i++)
            {
                char c = value[i];
                if (c == '/' || c == '\\' || c == ':' || c == '\0' || Char.IsControl(c)) return false;
                if (c == '*' || c == '?' || c == '"' || c == '<' || c == '>' || c == '|') return false;
            }
            return true;
        }
    }
}
