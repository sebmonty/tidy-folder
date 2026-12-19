using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;

namespace TidyFolder
{
    internal sealed class Folder
    {
        internal string Path, Project;
        internal long Bytes, StaleBytes, Files, RenderFrames;
        internal DateTime Written, Accessed;
        internal string LargestChild, OldestByBytes;
        internal long LargestChildBytes, OldChildBytes;

        internal void AddChild(Folder child)
        {
            Add(child.Bytes, child.StaleBytes, child.Files, child.Written, child.Accessed);
            RenderFrames += child.RenderFrames;
            if (child.Bytes > LargestChildBytes)
            {
                LargestChild = child.Path;
                LargestChildBytes = child.Bytes;
            }
            if (child.StaleBytes > OldChildBytes)
            {
                OldestByBytes = child.Path;
                OldChildBytes = child.StaleBytes;
            }
        }

        internal void Add(long size, long stale, long count, DateTime written, DateTime accessed)
        {
            Bytes += size;
            StaleBytes += stale;
            Files += count;
            if (written > Written) Written = written;
            if (accessed > Accessed) Accessed = accessed;
        }
    }

    internal sealed class Scan
    {
        internal const long Large = 100L * 1024 * 1024;
        internal readonly DateTime Cutoff = DateTime.UtcNow.AddDays(-180);
        internal readonly List<Entry> Largest = new List<Entry>(), Stale = new List<Entry>(), Cloud = new List<Entry>();
        internal readonly List<Folder> Folders = new List<Folder>(), Projects = new List<Folder>();
        readonly List<Folder> oldFolders = new List<Folder>(), oldProjects = new List<Folder>();
        internal readonly List<Model> Models = new List<Model>();
        internal readonly List<Pair> Pairs = new List<Pair>();
        internal readonly List<string> Issues = new List<string>();
        internal long Skipped, HardLinks, CloudCount, HashSkipped, Candidates, Hashed;
        internal bool Limited;
        internal string Root;
        internal Folder Total;
        internal readonly HashSet<string> ReviewRoots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        readonly HashSet<string> links = new HashSet<string>();
        readonly Dictionary<long, List<Entry>> sizes = new Dictionary<long, List<Entry>>();
        readonly Dictionary<string, Store> stores = new Dictionary<string, Store>(StringComparer.OrdinalIgnoreCase);
        readonly CancellationToken token;
        readonly Action<string> report;
        readonly string state;
        readonly bool duplicates;
        long visited;
        DateTime next;

        internal Scan(string stateDirectory, bool compare, CancellationToken cancellation, Action<string> progress)
        {
            state = stateDirectory;
            duplicates = compare;
            token = cancellation;
            report = progress;
        }

        internal void Run(string path)
        {
            Root = Disk.Local(path);
            Disk.CheckDirectory(Root);
            if (Disk.Under(Root, state)) throw new IOException("Choose a folder outside Tidy Folder's local state.");
            Disk.Inspect(Root, true);
            // An explicitly selected scratch folder may be in AppData. Recycling still rejects AppData.
            string temp = Path.GetTempPath().TrimEnd('\\');
            bool scratch = temp.Length > 3 && Disk.Under(Root, temp);
            bool restricted = Disk.SystemName(Path.GetFileName(Root)) || (Disk.SystemName(Root) && !scratch);
            // Explore can start inside an existing render tree, below its named folder.
            bool renderTree = Root.Split('\\').Any(RenderFolders.Contains);
            Total = Walk(Root, 0, restricted, Disk.CloudName(Root), null, null, renderTree);
            token.ThrowIfCancellationRequested();
            foreach (Store store in stores.Values)
            {
                token.ThrowIfCancellationRequested();
                Models.AddRange(store.Resolve(token));
            }
            // Back retains reports, not the per-file deduplication and manifest work sets.
            stores.Clear();
            links.Clear();
            if (!duplicates) return;
            try { Compare(); }
            finally { sizes.Clear(); }
        }

        void Compare()
        {
            foreach (var group in sizes.Values)
            {
                token.ThrowIfCancellationRequested();
                if (group.Count < 2) continue;
                var originals = new Dictionary<string, Entry>();
                foreach (Entry e in group)
                {
                    token.ThrowIfCancellationRequested();
                    if (IsReviewRoot(e.Path)) { HashSkipped++; continue; }
                    Progress("Comparing", Hashed);
                    try
                    {
                        string hash = Duplicates.Hash(e, token);
                        Hashed++;
                        Entry keeper;
                        if (!originals.TryGetValue(hash, out keeper)) originals.Add(hash, e);
                        else if (keeper.Id != e.Id)
                        {
                            Pairs.Add(new Pair { Keeper = keeper, Extra = e, Digest = hash });
                            if (Pairs.Count >= 1000) { Limited = true; return; }
                        }
                    }
                    catch (Exception ex)
                    {
                        if (!Disk.Expected(ex)) throw;
                        HashSkipped++;
                    }
                }
            }
        }

        internal bool IsReviewRoot(string path)
        {
            for (string p = path; p != null; p = Path.GetDirectoryName(p))
                if (ReviewRoots.Contains(p)) return true;
            return false;
        }

        internal static bool StaleAt(Entry e, DateTime cutoff)
        {
            return e.Length >= Large && e.Written.Year > 1601 && e.Written <= cutoff;
        }

        internal void RankFolder(Folder folder, bool root)
        {
            if (!root)
            {
                Rank(Folders, folder, f => f.Bytes);
                Rank(oldFolders, folder, f => f.StaleBytes, f => f.Bytes);
            }
            if (folder.Project != null)
            {
                Rank(Projects, folder, f => f.Bytes);
                Rank(oldProjects, folder, f => f.StaleBytes, f => f.Bytes);
            }
        }

        internal List<Folder> FolderRows(bool projects, bool byOld, bool showAll)
        {
            List<Folder> ranked = projects ? (byOld ? oldProjects : Projects) : (byOld ? oldFolders : Folders);
            if (showAll) return ranked;
            var largest = new Dictionary<string, long>(StringComparer.Ordinal);
            foreach (Folder child in ranked)
            {
                string parent = Path.GetDirectoryName(child.Path);
                if (parent == null) continue;
                long current;
                if (!largest.TryGetValue(parent, out current) || child.Bytes > current)
                    largest[parent] = child.Bytes;
            }
            // ceil(99% of bytes), without multiplication overflow or floating-point rounding.
            return ranked.Where(delegate(Folder f) {
                long child;
                return f.Bytes <= 0 || !largest.TryGetValue(f.Path, out child) || child < f.Bytes - f.Bytes / 100;
            }).ToList();
        }

        static void Rank<T>(List<T> items, T item, Func<T, long> key, Func<T, long> tie = null)
        {
            long size = key(item);
            if (items.Count >= 250 && size < key(items[items.Count - 1])) return;
            int pos = items.Count;
            while (pos > 0)
            {
                T previous = items[pos - 1];
                long before = key(previous);
                if (before > size || (before == size && (tie == null || tie(previous) >= tie(item)))) break;
                pos--;
            }
            if (pos >= 250) return;
            items.Insert(pos, item);
            if (items.Count > 250) items.RemoveAt(250);
        }

        void Progress(string stage, long count)
        {
            if (DateTime.UtcNow < next) return;
            report(stage + ": " + count.ToString("N0") + "  |  Skipped: " + Skipped.ToString("N0"));
            next = DateTime.UtcNow.AddMilliseconds(180);
        }

        void Skip(string path, string reason)
        {
            Skipped++;
            if (Issues.Count < 100) Issues.Add(reason + ": " + path);
        }

        static readonly HashSet<string> Markers = new HashSet<string>(new string[] {
            ".git", ".hg", "package.json", "Cargo.toml", "go.mod", "pyproject.toml", "Package.swift",
            "pom.xml", "build.gradle", "composer.json", "Gemfile", "CMakeLists.txt"
        }, StringComparer.OrdinalIgnoreCase);

        internal static bool ProjectMarker(string name)
        {
            return Markers.Contains(name) || name.EndsWith(".sln", StringComparison.OrdinalIgnoreCase) ||
                name.EndsWith(".csproj", StringComparison.OrdinalIgnoreCase);
        }

        static readonly HashSet<string> RenderFolders = new HashSet<string>(new string[] {
            "review", "frames", "renders", "render"
        }, StringComparer.OrdinalIgnoreCase);

        internal static bool NumberedPng(string name)
        {
            if (name.Length < 8 || !name.EndsWith(".png", StringComparison.OrdinalIgnoreCase)) return false;
            // Four digits immediately before the extension suffice, regardless of padding width.
            for (int i = name.Length - 8; i < name.Length - 4; i++)
                if (name[i] < '0' || name[i] > '9') return false;
            return true;
        }

        Store GetStore(string root)
        {
            Store store;
            if (!stores.TryGetValue(root, out store))
            {
                store = new Store(root);
                stores.Add(root, store);
                ReviewRoots.Add(root);
            }
            return store;
        }

        Folder Walk(string path, int depth, bool restricted, bool cloud, Store store, string branch, bool renderTree)
        {
            var folder = new Folder { Path = path };
            try
            {
                FileAttributes attr = File.GetAttributes(path);
                if (depth > 96 || (attr & FileAttributes.ReparsePoint) != 0 || Disk.IsRemote(attr))
                    throw new IOException("Depth limit, link or offline directory");
                restricted |= depth != 0 && (attr & Disk.Unsafe) != 0;
                foreach (string child in Directory.EnumerateFileSystemEntries(path))
                {
                    token.ThrowIfCancellationRequested();
                    Progress("Inspecting", ++visited);
                    string name = Path.GetFileName(child);
                    if (name.Equals("$RECYCLE.BIN", StringComparison.OrdinalIgnoreCase) ||
                        name.Equals("System Volume Information", StringComparison.OrdinalIgnoreCase) ||
                        Disk.Under(child, state)) { Skip(child, "Excluded"); continue; }
                    if (ProjectMarker(name) && !restricted && !cloud && store == null && folder.Project == null)
                    {
                        folder.Project = name;
                        ReviewRoots.Add(path);
                    }
                    try
                    {
                        if (child.Length >= 248) throw new IOException("Path length limit");
                        Disk.CheckName(name);
                        FileAttributes flags = File.GetAttributes(child);
                        bool remote = cloud || Disk.CloudName(name) || Disk.IsRemote(flags);
                        bool linked = (flags & FileAttributes.ReparsePoint) != 0;
                        if ((flags & FileAttributes.Directory) != 0)
                        {
                            Store inside = store;
                            string section = branch;
                            string lower = name.ToLowerInvariant();
                            if (store == null && (lower == "blobs" || lower == "manifests") &&
                                (path == Root || Path.GetFileName(path).Equals("models", StringComparison.OrdinalIgnoreCase) ||
                                String.Equals(path, Environment.GetEnvironmentVariable("OLLAMA_MODELS"), StringComparison.OrdinalIgnoreCase)))
                            {
                                inside = GetStore(path);
                                section = lower;
                                if (section == "manifests") inside.HasManifests = true;
                                if (remote) inside.Incomplete = true;
                            }
                            if (linked || Disk.IsRemote(flags))
                            {
                                if (inside != null) inside.Incomplete = true;
                                Skip(child, "Link or offline folder");
                                continue;
                            }
                            Folder sub = Walk(child, depth + 1, restricted || Disk.SystemName(name), remote, inside, section,
                                renderTree || RenderFolders.Contains(name));
                            folder.AddChild(sub);
                            continue;
                        }
                        if (remote)
                        {
                            CloudCount++;
                            var info = new FileInfo(child);
                            Rank(Cloud, new Entry { Path = child, Cloud = true, ReviewOnly = true, Length = info.Length,
                                Written = info.LastWriteTimeUtc, Accessed = info.LastAccessTimeUtc }, e => e.Length);
                            if (store != null) store.Incomplete = true;
                            continue;
                        }
                        if (linked) throw new IOException("Link");
                        Entry file = Disk.Inspect(child, false);
                        if ((file.Attributes & FileAttributes.Directory) != 0) throw new IOException("Changed type");
                        file.ReviewOnly = restricted || store != null || file.Links != 1 || file.Id == null ||
                            (file.Attributes & Disk.Unsafe) != 0;
                        if (store != null) store.Observe(branch, file);
                        if (file.Links > 1)
                        {
                            if (file.Id == null) throw new IOException("Unknown hard link");
                            if (!links.Add(file.Id)) { HardLinks++; continue; }
                        }
                        // Identical images can be intentional holds in a sequence.
                        if (renderTree && !file.ReviewOnly && NumberedPng(name))
                        {
                            file.RenderFrame = true;
                            file.ReviewOnly = true;
                            folder.RenderFrames++;
                        }
                        bool old = file.Written.Year > 1601 && file.Written <= Cutoff;
                        folder.Add(file.Allocated, old ? file.Allocated : 0, 1, file.Written, file.Accessed);
                        Rank(Largest, file, e => e.Allocated);
                        if (StaleAt(file, Cutoff)) Rank(Stale, file, e => e.Allocated);
                        if (duplicates && !file.ReviewOnly && file.Length > 0)
                        {
                            if (++Candidates > 100000) { Limited = true; continue; }
                            List<Entry> bucket;
                            if (!sizes.TryGetValue(file.Length, out bucket)) sizes.Add(file.Length, bucket = new List<Entry>());
                            bucket.Add(file);
                        }
                    }
                    catch (Exception ex)
                    {
                        if (!Disk.Expected(ex)) throw;
                        if (store != null) store.Incomplete = true;
                        Skip(child, ex.Message);
                    }
                }
            }
            catch (Exception ex)
            {
                if (!Disk.Expected(ex)) throw;
                if (store != null) store.Incomplete = true;
                Skip(path, ex.Message);
            }
            RankFolder(folder, depth == 0);
            return folder;
        }
    }
}
