using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.IO;
using System.Text;

namespace AesPicker
{
    /// <summary>One UTF-8 catalog.tsv row.  Sequence is intentionally kept as a .NET string without normalization.</summary>
    public sealed class CatalogEntry
    {
        public CatalogEntry(string id, string sequence, string nameZh, string nameEn,
            string groupZh, string version, string keywords, string previewKind)
        {
            Id = id ?? String.Empty;
            Sequence = sequence ?? String.Empty;
            NameZh = nameZh ?? String.Empty;
            NameEn = nameEn ?? String.Empty;
            GroupZh = groupZh ?? String.Empty;
            Version = version ?? String.Empty;
            Keywords = keywords ?? String.Empty;
            PreviewKind = previewKind ?? String.Empty;
            CodePoints = BuildCodePoints(Sequence);
            SearchIndex = BuildSearchIndex();
        }

        public string Id { get; private set; }
        public string Sequence { get; private set; }
        public string NameZh { get; private set; }
        public string NameEn { get; private set; }
        public string GroupZh { get; private set; }
        public string Version { get; private set; }
        public string Keywords { get; private set; }
        public string PreviewKind { get; private set; }
        public string CodePoints { get; private set; }
        internal string SearchIndex { get; private set; }

        public string DisplayName
        {
            get
            {
                if (!String.IsNullOrEmpty(NameZh) && !String.IsNullOrEmpty(NameEn)) return NameZh + " / " + NameEn;
                if (!String.IsNullOrEmpty(NameZh)) return NameZh;
                if (!String.IsNullOrEmpty(NameEn)) return NameEn;
                return Id;
            }
        }

        private string BuildSearchIndex()
        {
            return Catalog.Fold(Id + " " + Sequence + " " + NameZh + " " + NameEn + " " +
                GroupZh + " " + Version + " " + Keywords + " " + CodePoints);
        }

        internal static string BuildCodePoints(string value)
        {
            if (String.IsNullOrEmpty(value)) return String.Empty;
            StringBuilder result = new StringBuilder();
            for (int i = 0; i < value.Length; i++)
            {
                int codePoint;
                if (Char.IsHighSurrogate(value[i]) && i + 1 < value.Length && Char.IsLowSurrogate(value[i + 1]))
                {
                    codePoint = Char.ConvertToUtf32(value[i], value[i + 1]);
                    i++;
                }
                else
                {
                    codePoint = value[i];
                }
                if (result.Length > 0) result.Append(' ');
                result.Append("U+");
                result.Append(codePoint.ToString("X"));
            }
            return result.ToString();
        }
    }

    /// <summary>Loads and searches the tab-separated, UTF-8 catalog supplied with the panel package.</summary>
    public sealed class Catalog
    {
        private readonly List<CatalogEntry> _entries;
        private readonly Dictionary<string, CatalogEntry> _byId;
        private readonly List<string> _groups;
        private readonly string _latestVersion;
        private readonly ReadOnlyCollection<CatalogEntry> _entryView;
        private readonly ReadOnlyCollection<string> _groupView;

        private Catalog(List<CatalogEntry> entries)
        {
            _entries = entries;
            _byId = new Dictionary<string, CatalogEntry>(StringComparer.Ordinal);
            _groups = new List<string>();
            foreach (CatalogEntry entry in entries)
            {
                _byId.Add(entry.Id, entry);
                if (!String.IsNullOrEmpty(entry.GroupZh) && !_groups.Contains(entry.GroupZh)) _groups.Add(entry.GroupZh);
            }
            _latestVersion = FindLatestVersion(entries);
            _entryView = _entries.AsReadOnly();
            _groupView = _groups.AsReadOnly();
        }

        public IList<CatalogEntry> Entries { get { return _entryView; } }
        public IList<string> Groups { get { return _groupView; } }
        public string LatestVersion { get { return _latestVersion; } }

        public static Catalog Load(string dataRoot)
        {
            return FromLines(PickerAssets.ReadCatalog(dataRoot));
        }

        public static Catalog FromLines(IEnumerable<string> lines)
        {
            if (lines == null) throw new ArgumentNullException("lines");
            List<CatalogEntry> entries = new List<CatalogEntry>();
            HashSet<string> seen = new HashSet<string>(StringComparer.Ordinal);
            int lineNumber = 0;
            foreach (string raw in lines)
            {
                lineNumber++;
                if (String.IsNullOrEmpty(raw)) continue;
                string[] values = raw.Split('\t');
                if (values.Length != 8) throw new InvalidDataException("catalog.tsv 第 " + lineNumber + " 行必须包含 8 列。");
                for (int i = 0; i < values.Length; i++)
                {
                    if (values[i].IndexOf('\0') >= 0) throw new InvalidDataException("catalog.tsv 第 " + lineNumber + " 行包含无效字符。");
                }
                if (String.IsNullOrEmpty(values[0]) || String.IsNullOrEmpty(values[1]))
                {
                    throw new InvalidDataException("catalog.tsv 第 " + lineNumber + " 行缺少 id 或 Unicode 序列。");
                }
                if (!seen.Add(values[0])) throw new InvalidDataException("catalog.tsv 存在重复 id：" + values[0]);
                entries.Add(new CatalogEntry(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7]));
            }
            if (entries.Count == 0) throw new InvalidDataException("catalog.tsv 没有可用表情条目。");
            return new Catalog(entries);
        }

        /// <summary>
        /// Multiple query words are an AND query.  It searches Chinese and English labels, keywords,
        /// literal emoji, ids, and U+ / bare hexadecimal code points.  category accepts 全部, 最新,
        /// 最近, or an exact Chinese group name.
        /// </summary>
        public IList<CatalogEntry> Search(string query, string category, IEnumerable<string> recentIds)
        {
            List<string> terms = SplitTerms(query);
            bool recentOnly = String.Equals(category, "最近", StringComparison.Ordinal);
            IEnumerable<CatalogEntry> candidates = _entries;
            if (recentOnly)
            {
                List<CatalogEntry> recent = new List<CatalogEntry>();
                if (recentIds != null)
                {
                    HashSet<string> added = new HashSet<string>(StringComparer.Ordinal);
                    foreach (string id in recentIds)
                    {
                        CatalogEntry entry;
                        if (id != null && added.Add(id) && _byId.TryGetValue(id, out entry)) recent.Add(entry);
                    }
                }
                candidates = recent;
            }

            List<CatalogEntry> result = new List<CatalogEntry>();
            foreach (CatalogEntry entry in candidates)
            {
                if (!MatchesCategory(entry, category, recentOnly)) continue;
                bool matches = true;
                foreach (string term in terms)
                {
                    if (entry.SearchIndex.IndexOf(term, StringComparison.Ordinal) < 0)
                    {
                        matches = false;
                        break;
                    }
                }
                if (matches) result.Add(entry);
            }
            if (terms.Count != 0)
            {
                string exact = String.Join(" ", terms);
                var first = new List<CatalogEntry>();
                var others = new List<CatalogEntry>();
                foreach (var entry in result)
                {
                    bool match = entry.Sequence == exact || entry.NameZh == exact ||
                        String.Equals(entry.NameEn, exact, StringComparison.OrdinalIgnoreCase) ||
                        String.Equals(entry.Id, exact, StringComparison.OrdinalIgnoreCase) ||
                        String.Equals(entry.Id.Replace('-', ' '), exact, StringComparison.OrdinalIgnoreCase);
                    (match ? first : others).Add(entry);
                }
                first.AddRange(others);
                return first;
            }
            return result;
        }

        private bool MatchesCategory(CatalogEntry entry, string category, bool recentOnly)
        {
            if (recentOnly || String.IsNullOrEmpty(category) || category == "全部" || category == "All") return true;
            if (category == "最新") return String.Equals(entry.Version, _latestVersion, StringComparison.Ordinal);
            return String.Equals(entry.GroupZh, category, StringComparison.Ordinal);
        }

        private static List<string> SplitTerms(string query)
        {
            List<string> terms = new List<string>();
            if (String.IsNullOrEmpty(query)) return terms;
            StringBuilder current = new StringBuilder();
            string folded = Fold(query);
            for (int i = 0; i < folded.Length; i++)
            {
                char c = folded[i];
                if (Char.IsWhiteSpace(c) || c == ',' || c == '，' || c == ';' || c == '；')
                {
                    AddTerm(terms, current);
                }
                else
                {
                    current.Append(c);
                }
            }
            AddTerm(terms, current);
            return terms;
        }

        private static void AddTerm(List<string> terms, StringBuilder value)
        {
            if (value.Length == 0) return;
            string term = value.ToString();
            value.Length = 0;
            if (term.StartsWith("u+", StringComparison.Ordinal)) term = term.Substring(2);
            if (term.Length > 0) terms.Add(term);
        }

        internal static string Fold(string value)
        {
            return (value ?? String.Empty).ToLowerInvariant();
        }

        private static string FindLatestVersion(IEnumerable<CatalogEntry> entries)
        {
            string latest = String.Empty;
            foreach (CatalogEntry entry in entries)
            {
                if (CompareVersions(entry.Version, latest) > 0) latest = entry.Version;
            }
            return latest;
        }

        private static int CompareVersions(string left, string right)
        {
            if (String.IsNullOrEmpty(left)) return String.IsNullOrEmpty(right) ? 0 : -1;
            if (String.IsNullOrEmpty(right)) return 1;
            string[] a = left.Split('.');
            string[] b = right.Split('.');
            int length = Math.Max(a.Length, b.Length);
            for (int i = 0; i < length; i++)
            {
                int av = i < a.Length ? ParseVersionPart(a[i]) : 0;
                int bv = i < b.Length ? ParseVersionPart(b[i]) : 0;
                if (av != bv) return av.CompareTo(bv);
            }
            return String.Compare(left, right, StringComparison.Ordinal);
        }

        private static int ParseVersionPart(string value)
        {
            int number = 0;
            bool found = false;
            foreach (char c in value)
            {
                if (c < '0' || c > '9') break;
                found = true;
                if (number <= 214748364) number = number * 10 + (c - '0');
            }
            return found ? number : 0;
        }
    }

    /// <summary>Entry point consumed by the lifecycle host.  It owns the message loop but not installation or persistence.</summary>
}
