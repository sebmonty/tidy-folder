using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace TidyFolder
{
    // This executable does not link Desktop.cs or Recycle.cs.
    static class FixtureTests
    {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool CreateHardLink(string link, string target, IntPtr reserved);

        static int checks;
        static void Check(bool ok, string name)
        {
            if (!ok) throw new Exception("FAIL: " + name);
            checks++;
            Console.WriteLine("OK: " + name);
        }

        static void Reject(Action action, string name)
        {
            try { action(); }
            catch (IOException) { Check(true, name); return; }
            throw new Exception("Expected rejection: " + name);
        }

        static string Put(string folder, string name, string text)
        {
            string path = Path.Combine(folder, name);
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            using (var stream = new FileStream(path, FileMode.CreateNew, FileAccess.Write))
            {
                byte[] bytes = Encoding.UTF8.GetBytes(text);
                stream.Write(bytes, 0, bytes.Length);
            }
            return path;
        }

        static Scan Read(string root, bool compare)
        {
            var scan = new Scan(Path.Combine(root, "state"), compare, CancellationToken.None, delegate { });
            scan.Run(root);
            return scan;
        }

        static string Layer(char id)
        {
            return "{\"digest\":\"sha256:" + new string(id, 64) + "\",\"size\":8192}";
        }

        static string Manifest(char id)
        {
            return "{\"config\":" + Layer('a') + ",\"layers\":[" + Layer(id) + "," + Layer(id) + "]}";
        }

        static void ModelChecks(string root)
        {
            string store = Path.Combine(root, "models");
            long all = 0, shared = 0;
            foreach (char id in "abc")
            {
                string path = Put(store, @"blobs\sha256-" + new string(id, 64), new string(id, 8192));
                long size = Disk.Inspect(path, true).Allocated;
                all += size;
                if (id == 'a') shared = size;
            }
            Put(store, @"manifests\registry\library\one\latest", Manifest('b'));
            Put(store, @"manifests\registry\library\two\latest", Manifest('c'));
            Scan result = Read(store, false);
            Check(result.Models.Count == 3 && result.Models[0].Bytes == all && result.Models[0].Count == 3,
                "store totals use distinct allocated blobs");
            Check(result.Models.Skip(1).All(m => m.Complete && m.Count == 2 && m.Shared == shared) &&
                result.Models.Skip(1).Sum(m => m.Unique) == all - shared, "repeated references vs shared blobs");
            Put(store, @"manifests\registry\library\missing\latest", Manifest('d'));
            Check(Read(store, false).Models.All(m => !m.Complete && m.Unique == 0), "missing blob suppresses single-reference claims");
            Put(store, @"manifests\registry\library\broken\latest", "{");
            Check(Read(store, false).Models.Any(m => m.Note != null), "malformed manifest handled");
        }

        static void RankingChecks(string root)
        {
            // Synthetic metadata: exercise the exact boundary without relying on NTFS allocation units.
            var ranking = new Scan(root, false, CancellationToken.None, delegate { });
            var parent = new Folder { Path = Path.Combine(root, "parent"), Bytes = 10000, Project = ".git" };
            var child = new Folder { Path = Path.Combine(parent.Path, "child"), Bytes = 9900 };
            var sibling = new Folder { Path = Path.Combine(root, "parent2"), Bytes = 9950 };
            ranking.RankFolder(parent, false);
            ranking.RankFolder(sibling, false);
            Check(ranking.FolderRows(false, false, false).Count == 2, "a similar sibling never hides a parent");
            ranking.RankFolder(child, false);
            Check(ranking.FolderRows(false, false, false).SequenceEqual(new Folder[] { sibling, child }),
                "direct child at exactly 99 percent replaces parent");
            Check(ranking.FolderRows(false, false, true).Count == 3 &&
                ranking.FolderRows(true, false, false).Single() == parent, "show all and no cross-view collapse");
            child.Bytes = 9899;
            Check(ranking.FolderRows(false, false, false).Contains(parent), "98.99 percent stays visible");
            child.Bytes = 9900;
            var leaf = new Folder { Path = Path.Combine(child.Path, "leaf"), Bytes = 9900 };
            ranking.RankFolder(leaf, false);
            Check(ranking.FolderRows(false, true, false).SequenceEqual(new Folder[] { sibling, leaf }),
                "collapse chains to their deepest ranked child");
            var empty = new Folder { Path = Path.Combine(root, "empty") };
            ranking.RankFolder(empty, false);
            ranking.RankFolder(new Folder { Path = Path.Combine(empty.Path, "sub") }, false);
            Check(ranking.FolderRows(false, false, false).Contains(empty), "zero-size parents stay visible");

            var capped = new Scan(root, false, CancellationToken.None, delegate { });
            for (int i = 0; i < 250; i++)
                capped.RankFolder(new Folder { Path = Path.Combine(root, "fresh" + i), Bytes = 1000 + i,
                    Project = ".git" }, false);
            var cold = new Folder { Path = Path.Combine(root, "cold"), Bytes = 500, StaleBytes = 499, Project = ".git" };
            capped.RankFolder(cold, false);
            foreach (bool projects in new bool[] { false, true })
            {
                List<Folder> bySize = capped.FolderRows(projects, false, true);
                List<Folder> byOld = capped.FolderRows(projects, true, true);
                Check(bySize.Count == 250 && !bySize.Contains(cold) && byOld.Count == 250 &&
                    byOld[0] == cold && byOld[1].Bytes == 1249, "independent old-byte ranking and size tie-break: " +
                    (projects ? "projects" : "folders"));
            }
        }

        static void RenderChecks(string root)
        {
            Check(Scan.NumberedPng("0000.png") && Scan.NumberedPng("shot.123456.PNG"),
                "four or more trailing digits, including a bare frame number");
            foreach (string name in new string[] { "a123.png", "0001-final.png", "shot0001.jpg",
                "0001.png.bak", "a123b456.png", "poster.png", "000\u0661.png" })
                Check(!Scan.NumberedPng(name), "not a numbered PNG: " + name);

            string tree = Path.Combine(root, "animation");
            string first = Put(tree, @"ReViEw\shot\a0001.PNG", "hold");
            Put(tree, @"ReViEw\shot\a0002.png", "hold");
            Put(tree, @"frames\0001.png", "hold");
            Put(tree, @"RENDER\pass\image.10000.png", "hold");
            Put(tree, @"renders\shot0001.png", "hold");
            Put(tree, @"preview\shot0001.png", "regular");
            Put(tree, @"rendered\shot0001.png", "regular");
            Put(tree, @"frames\OneDrive - Fixture\cloud0001.png", "hold");
            Put(tree, @"frames\node_modules\managed0001.png", "hold");

            Scan result = Read(tree, true);
            Check(result.Total.RenderFrames == 5 && result.Total.Files == 8 &&
                result.Total.Bytes == result.Largest.Sum(e => e.Allocated),
                "local frame rollup preserves ordinary allocation totals");
            Check(result.Largest.Count(e => e.RenderFrame && e.ReviewOnly) == 5 &&
                result.Cloud.Single().ReviewOnly && !result.Cloud.Single().RenderFrame &&
                result.Largest.Single(e => e.Path.EndsWith("managed0001.png")).ReviewOnly,
                "frames are review only; cloud and managed protections remain");
            Check(result.Candidates == 2 && result.Hashed == 2 && result.Pairs.Count == 1,
                "repeated frames bypass hashing while similar folder names remain ordinary");
            string shot = Path.GetDirectoryName(first);
            Check(result.Folders.Single(f => f.Path == Path.GetDirectoryName(shot)).RenderFrames == 2,
                "nested frames roll up to their review folder");
            Scan scoped = Read(shot, false);
            Check(scoped.Total.RenderFrames == 2 && scoped.Largest.All(e => e.RenderFrame && e.ReviewOnly),
                "metadata-only Explore retains render context above the scan root");
        }

        static void Run(string root)
        {
            RankingChecks(root);
            Reject(delegate { Disk.Local(@"\\invalid\share"); }, "reject UNC before probing");
            Reject(delegate { Disk.Local(@"C:\file:stream"); }, "reject alternate path syntax");
            DateTime cutoff = DateTime.UtcNow.AddDays(-180);
            var large = new Entry { Length = Scan.Large, Written = cutoff, Accessed = DateTime.UtcNow };
            Check(Scan.StaleAt(large, cutoff), "stale boundary is inclusive, not based on access");
            large.Length--;
            Check(!Scan.StaleAt(large, cutoff), "small file is not stale-large");

            string a = Put(root, @"work\a.dat", new string('x', 16384));
            string b = Put(root, @"work\b.dat", new string('x', 16384));
            Put(root, @"work\c.dat", new string('y', 16384));
            Put(root, @"OneDrive - Fixture\remote.bin", new string('x', 16384));
            Put(root, @"project\package.json", "{}");
            Put(root, @"project\also.dat", new string('x', 16384));
            string link = Put(root, "link-original.dat", new string('h', 8192));
            Check(CreateHardLink(Path.Combine(root, "link-other.dat"), link, IntPtr.Zero), "fixture hard link");
            Scan metadata = Read(root, false);
            Check(metadata.Total.Files == 6 && metadata.HardLinks == 1 && metadata.Total.Bytes ==
                metadata.Largest.Sum(e => e.Allocated), "allocated rollup and hard-link deduplication");
            Check(metadata.CloudCount == 1 && metadata.Cloud[0].Length == 16384, "cloud logical-only accounting");
            Check(metadata.Projects.Count == 1 && metadata.Projects[0].Files == 2, "separate project review");
            Scan scoped = Read(metadata.Projects[0].Path, false);
            Check(scoped.Total.Files == 2 && scoped.Total.Bytes == metadata.Projects[0].Bytes &&
                scoped.Hashed == 0 && scoped.Largest.All(e => Disk.Under(e.Path, scoped.Root)), "scoped project metadata only");
            Check(metadata.Hashed == 0 && metadata.Pairs.Count == 0, "default comparisons off");
            Scan result = Read(root, true);
            Check(result.Pairs.Count == 1 && result.Hashed == 3, "one exact pair, no project/cloud/links or same-size mismatch");
            Pair pair = result.Pairs.Single();
            if (pair.Keeper.Path != a) pair = pair.Reverse();
            Check(pair.Keeper.Path == a && pair.Extra.Path == b, "explicit keeper selection");
            bool called = false;
            Duplicates.WithVerifiedPair(pair, CancellationToken.None, delegate { called = true; });
            Check(called, "byte-verified no-op callback");

            string state = Path.Combine(root, "state");
            using (var journal = new Journal(state))
            {
                journal.Write("Keep", a, "");
                journal.Write("Never Delete", Path.GetDirectoryName(b), "");
            }
            using (var journal = new Journal(state))
            {
                var marks = journal.Snapshot();
                Check(journal.Records.Count == 3 && Journal.Protection(marks, a) == "Never Delete",
                    "persistent history and ancestor priority");
                Check(Journal.Protection(marks, Path.Combine(root, @"work2\b.dat")) == null, "component boundary");
                journal.Write("Unprotect", Path.GetDirectoryName(b), "");
                Check(Journal.Protection(journal.Snapshot(), a) == "Keep", "nested Keep survives explicit removal");
            }
            File.AppendAllText(Path.Combine(state, "history.v1"), "partial");
            Reject(delegate { using (var unused = new Journal(state)) { } }, "torn history fails closed");

            // Use synthetic paths to isolate protection policy from the managed TEMP directory.
            var fake = new Pair { Keeper = new Entry { Id = "a", Links = 1, Path = @"C:\data\a" },
                Extra = new Entry { Id = "b", Links = 1, Path = @"C:\data\b" } };
            var flags = new Dictionary<string, string>();
            Duplicates.CheckPolicy(fake, flags, @"C:\data");
            flags.Add(@"C:\data", "Keep");
            Reject(delegate { Duplicates.CheckPolicy(fake, flags, @"C:\data"); }, "protected subtree blocks action");
            flags.Clear();
            fake.Extra.Links = 2;
            Reject(delegate { Duplicates.CheckPolicy(fake, flags, @"C:\data"); }, "hard link blocked");

            using (var stream = new FileStream(b, FileMode.Open, FileAccess.Write)) stream.WriteByte(97);
            File.SetLastWriteTimeUtc(b, pair.Extra.Written);
            Reject(delegate { Duplicates.WithVerifiedPair(pair, CancellationToken.None,
                delegate { throw new Exception("Unexpected dispatch"); }); }, "same length and restored timestamp cannot bypass recheck");
            using (var alt = Disk.Open(a + ":fixture", 0x40000000, FileShare.None, 1)) { }
            Reject(delegate { Disk.NoExtraStreams(a); }, "named stream is not an ordinary duplicate");
            ModelChecks(root);
            RenderChecks(root);
            string tree = Path.Combine(root, "ages");
            string aged = Put(tree, @"old\small.dat", new string('o', 8192));
            File.SetLastWriteTimeUtc(aged, DateTime.UtcNow.AddDays(-181));
            Put(tree, @"new\large.dat", new string('n', 32768));
            Scan ages = Read(tree, false);
            Check(ages.Total.StaleBytes == Disk.Inspect(aged, true).Allocated &&
                ages.Total.OldestByBytes == Path.GetDirectoryName(aged) &&
                ages.FolderRows(false, true, false)[0].Path == ages.Total.OldestByBytes &&
                ages.Stale.Count == 0, "old bytes include small files and guide the next folder");
            var cancelled = new CancellationToken(true);
            try
            {
                new Scan(state, false, cancelled, delegate { }).Run(root);
                throw new Exception("Cancellation ignored");
            }
            catch (OperationCanceledException) { Check(true, "cancellation"); }
        }

        static int Main()
        {
            try
            {
                string temp = Disk.Local(Path.GetTempPath());
                Disk.CheckDirectory(temp);
                if (Disk.CloudName(temp) || new DriveInfo(Path.GetPathRoot(temp)).DriveFormat != "NTFS")
                    throw new IOException("Tests require a local, non-synced NTFS TEMP.");
                string root = Path.Combine(temp, "TidyFixture-" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(root);
                Console.WriteLine("Disposable fixture (retained): " + root);
                Run(root);
                Console.WriteLine("PASS: " + checks);
                return 0;
            }
            catch (Exception ex) { Console.Error.WriteLine(ex); return 1; }
        }
    }
}
