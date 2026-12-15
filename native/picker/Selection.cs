using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Windows.Media.Imaging;
using AppleEmoji.UI;

namespace AesPicker
{
    internal sealed class CollectionState
    {
        public List<string> Favorites { get; set; }
        public Dictionary<string, string> Tones { get; set; }
        public CollectionState()
        {
            Favorites = new List<string>();
            Tones = new Dictionary<string, string>();
        }
    }

    internal sealed class Selection
    {
        private readonly Catalog catalog;
        private readonly string dataRoot;
        private readonly Dictionary<string, List<CatalogEntry>> families = new Dictionary<string, List<CatalogEntry>>();
        private readonly Dictionary<string, string> familyOf = new Dictionary<string, string>();
        private readonly Dictionary<string, BitmapSource> images = new Dictionary<string, BitmapSource>();
        private readonly Queue<string> decoded = new Queue<string>();
        private readonly string personalPath = Path.Combine(Preferences.Root, "collection.json");
        private readonly CollectionState personal;
        private readonly List<string> recent = new List<string>();
        internal const int Columns = 8;
        internal int DecodeCount { get; private set; }
        internal int ImageCount { get { return images.Count; } }

        internal Selection(Catalog source, string root)
        {
            catalog = source;
            dataRoot = root;
            personal = Preferences.Read<CollectionState>(personalPath);
            ReloadRecent();
            var skinModifiers = new Regex("-(?:1F3F[B-F]|FE0F)(?=-|$)");
            foreach (CatalogEntry entry in catalog.Entries)
            {
                string key = skinModifiers.Replace(entry.Id, "");
                // Mixed tones use a pair of hands in place of the single handshake codepoint.
                if (key == "1FAF1-200D-1FAF2") key = "1F91D";
                familyOf.Add(entry.Id, key);
                if (!families.ContainsKey(key)) families.Add(key, new List<CatalogEntry>());
                families[key].Add(entry);
            }
        }

        internal void ReloadRecent()
        {
            recent.Clear();
            if (File.Exists(Preferences.RecentPath)) recent.AddRange(File.ReadAllLines(Preferences.RecentPath));
        }

        internal BitmapSource Image(CatalogEntry entry)
        {
            BitmapSource image;
            if (images.TryGetValue(entry.Id, out image)) return image;
            image = Desktop.Decode(PickerAssets.ReadPng(dataRoot, entry.Id));
            if (decoded.Count == 192) images.Remove(decoded.Dequeue());
            images.Add(entry.Id, image);
            decoded.Enqueue(entry.Id);
            DecodeCount++;
            return image;
        }

        internal bool IsFavorite(CatalogEntry entry) { return personal.Favorites.Contains(entry.Id); }
        internal IList<CatalogEntry> Variants(CatalogEntry entry) { return families[familyOf[entry.Id]]; }

        internal void Favorite(CatalogEntry entry)
        {
            if (!personal.Favorites.Remove(entry.Id)) personal.Favorites.Insert(0, entry.Id);
            Preferences.Save(personalPath, personal);
        }

        internal void Choose(CatalogEntry entry)
        {
            if (Variants(entry).Count <= 1) return;
            personal.Tones[familyOf[entry.Id]] = entry.Id;
            Preferences.Save(personalPath, personal);
        }

        internal void Inserted(CatalogEntry entry)
        {
            ReloadRecent();
            recent.Remove(entry.Id);
            recent.Insert(0, entry.Id);
            if (recent.Count > 36) recent.RemoveRange(36, recent.Count - 36);
            Directory.CreateDirectory(Preferences.Root);
            File.WriteAllLines(Preferences.RecentPath, recent);
        }

        internal IList<CatalogEntry> Find(string query, string category)
        {
            if (category == "收藏") return catalog.Search(query, "最近", personal.Favorites);
            var hits = catalog.Search(query, category, recent);
            if (category == "最近" || !String.IsNullOrWhiteSpace(query)) return hits;
            var shown = new HashSet<string>();
            var list = new List<CatalogEntry>();
            foreach (var hit in hits)
            {
                string key = familyOf[hit.Id];
                if (!shown.Add(key)) continue;
                string preferred;
                var chosen = personal.Tones.TryGetValue(key, out preferred)
                    ? families[key].Find(item => item.Id == preferred) : null;
                list.Add(chosen ?? hit);
            }
            return list;
        }
    }

    internal sealed class Cell : INotifyPropertyChanged
    {
        private readonly Selection model;
        private bool selected;
        internal readonly CatalogEntry Entry;
        internal readonly int Index;

        internal Cell(Selection source, CatalogEntry entry, int index)
        {
            model = source;
            Entry = entry;
            Index = index;
        }

        public BitmapSource Image { get { return model.Image(Entry); } }
        public string Label { get { return Entry.DisplayName + "\n" + Entry.CodePoints + " · " + (Entry.PreviewKind == "apple" ? "Apple" : "Noto"); } }
        public bool Selected
        {
            get { return selected; }
            set { selected = value; Changed("Selected"); }
        }
        public bool Favorite { get { return model.IsFavorite(Entry); } }
        public bool HasVariants { get { return model.Variants(Entry).Count > 1; } }
        public event PropertyChangedEventHandler PropertyChanged;
        internal void Changed(string property)
        {
            var handler = PropertyChanged;
            if (handler != null) handler(this, new PropertyChangedEventArgs(property));
        }
    }
}
