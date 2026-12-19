using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Threading;
using Microsoft.Win32.SafeHandles;

namespace TidyFolder
{
    internal sealed class Pair
    {
        internal Entry Keeper, Extra;
        internal string Digest;
        internal Pair Reverse() { return new Pair { Keeper = Extra, Extra = Keeper, Digest = Digest }; }
    }

    internal static class Duplicates
    {
        internal static string Hash(Entry entry, CancellationToken token)
        {
            Disk.CheckDirectory(Path.GetDirectoryName(entry.Path));
            using (var handle = Disk.Open(entry.Path, 0x80000000, FileShare.Read, 3))
            {
                Validate(entry, handle);
                using (var stream = new FileStream(handle, FileAccess.Read))
                using (var sha = SHA256.Create())
                {
                    byte[] buffer = new byte[131072];
                    int n;
                    while ((n = stream.Read(buffer, 0, buffer.Length)) != 0)
                    {
                        token.ThrowIfCancellationRequested();
                        sha.TransformBlock(buffer, 0, n, buffer, 0);
                    }
                    sha.TransformFinalBlock(buffer, 0, 0);
                    Validate(entry, handle);
                    return Convert.ToBase64String(sha.Hash);
                }
            }
        }

        static void Validate(Entry old, SafeFileHandle handle)
        {
            Entry current = Disk.Read(old.Path, handle, true);
            if (old.ReviewOnly || old.Cloud || !old.Matches(current) || current.Length <= 0 ||
                (current.Attributes & (Disk.Unsafe | FileAttributes.Directory)) != 0)
                throw new IOException("The file changed or is not a safe, independent copy.");
        }

        internal static void CheckPolicy(Pair pair, Dictionary<string, string> marks, string root)
        {
            if (pair.Extra.Id == pair.Keeper.Id || pair.Extra.Length != pair.Keeper.Length ||
                !Disk.Under(pair.Extra.Path, root) || !Disk.Under(pair.Keeper.Path, root) ||
                String.Equals(pair.Extra.Path, pair.Keeper.Path, StringComparison.OrdinalIgnoreCase))
                throw new IOException("Expected two independent files inside the scan.");
            if (Journal.Protection(marks, pair.Extra.Path) != null) throw new IOException("This copy is protected.");
            foreach (Entry e in new Entry[] { pair.Extra, pair.Keeper })
                if (e.Cloud || e.ReviewOnly || e.Links != 1 || e.Id == null || Disk.CloudName(e.Path) ||
                    Disk.SystemName(e.Path) || (e.Attributes & (Disk.Unsafe | FileAttributes.ReadOnly |
                    FileAttributes.Encrypted | FileAttributes.SparseFile | FileAttributes.Directory)) != 0)
                    throw new IOException("Special or managed files are review only.");
        }

        internal static string BlockReason(Pair pair, Dictionary<string, string> marks, string root)
        {
            try
            {
                CheckPolicy(pair, marks, root);
                string profile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                foreach (Entry e in new Entry[] { pair.Keeper, pair.Extra })
                {
                    string path = Disk.Local(e.Path);
                    DriveInfo drive = new DriveInfo(Path.GetPathRoot(path));
                    if (drive.DriveType != DriveType.Fixed || drive.DriveFormat != "NTFS" || profile.Length < 3)
                        return "Recycle is limited to local fixed NTFS drives.";
                    bool ok = false;
                    foreach (string folder in new string[] { "Desktop", "Documents", "Downloads", "Pictures", "Videos", "Music" })
                        if (Disk.Under(path, Path.Combine(profile, folder))) ok = true;
                    if (!ok) return "Only ordinary files in your local personal folders can be recycled.";
                    string ext = Path.GetExtension(path).ToLowerInvariant();
                    if (ext == ".lnk" || ext == ".url" || ext == ".library-ms" || ext == ".search-ms" || ext == ".scf")
                        return "Shell items are review only.";
                }
                return null;
            }
            catch (Exception ex) { return ex.Message; }
        }

        // Lock against writers; never share delete access on the keeper. The shell needs it on the extra.
        internal static void WithVerifiedPair(Pair pair, CancellationToken token, Action operation)
        {
            var pins = new List<SafeFileHandle>();
            try
            {
                foreach (Entry e in new Entry[] { pair.Keeper, pair.Extra })
                {
                    foreach (string dir in Disk.Chain(Disk.Local(Path.GetDirectoryName(e.Path))))
                    {
                        var pin = Disk.Open(dir, 0x80, FileShare.ReadWrite, 3);
                        pins.Add(pin);
                        Entry d = Disk.Read(dir, pin, true);
                        if ((d.Attributes & FileAttributes.Directory) == 0 ||
                            (dir.Length > 3 && (d.Attributes & Disk.Unsafe) != 0 && !Disk.SystemName(dir)))
                            throw new IOException("Unsafe parent folder.");
                    }
                }
                using (var a = Disk.Open(pair.Keeper.Path, 0x80000000, FileShare.Read, 3))
                using (var b = Disk.Open(pair.Extra.Path, 0x80000000, FileShare.Read | FileShare.Delete, 3))
                {
                    Validate(pair.Keeper, a);
                    Validate(pair.Extra, b);
                    Disk.NoExtraStreams(pair.Keeper.Path);
                    Disk.NoExtraStreams(pair.Extra.Path);
                    using (var left = new FileStream(a, FileAccess.Read))
                    using (var right = new FileStream(b, FileAccess.Read))
                    using (var sha = SHA256.Create())
                    {
                        byte[] x = new byte[131072], y = new byte[x.Length];
                        int n;
                        while ((n = left.Read(x, 0, x.Length)) > 0)
                        {
                            token.ThrowIfCancellationRequested();
                            if (right.Read(y, 0, n) != n) throw new IOException("Different lengths.");
                            for (int i = 0; i < n; i++)
                                if (x[i] != y[i]) throw new IOException("Contents differ.");
                            sha.TransformBlock(x, 0, n, x, 0);
                        }
                        sha.TransformFinalBlock(x, 0, 0);
                        if (right.ReadByte() != -1 || Convert.ToBase64String(sha.Hash) != pair.Digest)
                            throw new IOException("Files changed since comparison.");
                        Validate(pair.Keeper, a);
                        Validate(pair.Extra, b);
                        token.ThrowIfCancellationRequested();
                        operation();
                    }
                }
            }
            finally { foreach (var pin in pins) pin.Dispose(); }
        }
    }
}
