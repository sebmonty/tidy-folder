using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using Microsoft.Win32.SafeHandles;

namespace TidyFolder
{
    internal sealed class Entry
    {
        internal string Path, Id;
        internal long Length, Allocated;
        internal DateTime Written, Accessed, Created;
        internal FileAttributes Attributes;
        internal uint Links;
        internal bool ReviewOnly, Cloud, RenderFrame;

        internal bool Matches(Entry other)
        {
            return Id != null && Id == other.Id && Links == 1 && other.Links == 1 &&
                Length == other.Length && Created == other.Created && Written == other.Written &&
                Attributes == other.Attributes;
        }
    }

    internal static class Disk
    {
        const uint Backup = 0x02000000, OpenLink = 0x00200000, NoRecall = 0x00100000;
        const FileAttributes Remote = (FileAttributes)(0x40000 | 0x400000 | 0x100000 | 0x80000) |
            FileAttributes.Offline;
        internal const FileAttributes Unsafe = Remote | FileAttributes.ReparsePoint |
            FileAttributes.System | FileAttributes.Hidden | FileAttributes.Device;

        [StructLayout(LayoutKind.Sequential)]
        struct Info
        {
            internal FileAttributes Flags;
            internal System.Runtime.InteropServices.ComTypes.FILETIME Created, Access, Written;
            internal uint Volume, High, Low, Links, IndexHigh, IndexLow;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct Standard
        {
            internal long Allocation, Size;
            internal uint Links;
            internal byte DeletePending, Directory;
        }

        [StructLayout(LayoutKind.Sequential, Size = 16)]
        struct Compression
        {
            internal long StoredBytes;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct StreamData
        {
            internal long Bytes;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 296)]
            internal string Name;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern SafeFileHandle CreateFile(string path, uint access, FileShare share, IntPtr security,
            uint disposition, uint flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool GetFileInformationByHandle(SafeFileHandle file, out Info info);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int kind, out Standard info, int size);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int kind, out Compression info, int size);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern uint GetFinalPathNameByHandle(SafeFileHandle file, System.Text.StringBuilder path, uint size, uint flags);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, ExactSpelling = true)]
        static extern IntPtr FindFirstStreamW(string path, int level, out StreamData data, uint flags);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, ExactSpelling = true)]
        static extern bool FindNextStreamW(IntPtr find, out StreamData data);
        [DllImport("kernel32.dll")]
        static extern bool FindClose(IntPtr find);

        internal static bool IsRemote(FileAttributes flags) { return (flags & Remote) != 0; }

        internal static bool Under(string path, string parent)
        {
            return String.Equals(path, parent, StringComparison.OrdinalIgnoreCase) ||
                path.StartsWith(parent.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase);
        }

        internal static bool CloudName(string path)
        {
            foreach (string name in path.Split('\\'))
            {
                string s = name.ToLowerInvariant();
                if (s.StartsWith("onedrive") || s.StartsWith("dropbox") || s.StartsWith("icloud") ||
                    s == "google drive" || s == "googledrive" || s == "my drive" || s == "shared drives" ||
                    s == "box" || s == "box sync" || s == "nextcloud") return true;
            }
            return false;
        }

        internal static bool SystemName(string path)
        {
            foreach (string part in path.Split('\\'))
            {
                string s = part.ToLowerInvariant();
                if (s == "windows" || s == "program files" || s == "program files (x86)" ||
                    s == "programdata" || s == "appdata" || s == "system volume information" ||
                    s == "$recycle.bin" || s == ".git" || s == ".ollama" || s == "node_modules" ||
                    s == ".venv" || s == "windowsapps" || s == "blobs" || s == "manifests") return true;
            }
            return false;
        }

        // Reject UNC, relative paths, streams, DOS devices and Win32 normalization aliases before probing.
        static readonly Regex Device = new Regex(@"^(con|prn|aux|nul|com[0-9]|lpt[0-9]|conin\$|conout\$) *(\.|$)",
            RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);
        static readonly char[] Invalid = Path.GetInvalidFileNameChars();
        static readonly Regex Bidi = new Regex(@"[\u202A-\u202E\u2066-\u2069]");
        internal static void CheckName(string name)
        {
            if (name.EndsWith(".") || name.EndsWith(" ") || Device.IsMatch(name) ||
                name.IndexOfAny(Invalid) >= 0 || Bidi.IsMatch(name))
                throw new IOException("Unsupported path component.");
        }

        internal static string Local(string path)
        {
            if (String.IsNullOrEmpty(path) || !Regex.IsMatch(path, @"^[a-zA-Z]:\\") ||
                path.IndexOf(':', 2) >= 0 || path.Length >= 248)
                throw new IOException("Choose a local drive or folder with a conventional Windows path.");
            if (path.Length > 3) path = path.TrimEnd('\\');
            if (path.Length < 3 || Path.GetFullPath(path) != path)
                throw new IOException("Use the full path without aliases.");
            foreach (string name in path.Substring(3).Split('\\')) CheckName(name);
            DriveType type = new DriveInfo(path.Substring(0, 3)).DriveType;
            if (type != DriveType.Fixed && type != DriveType.Removable)
                throw new IOException("Only local fixed and removable drives are supported.");
            return path;
        }

        internal static IEnumerable<string> Chain(string path)
        {
            string p = path.Substring(0, 3);
            yield return p;
            foreach (string part in path.Substring(3).Split('\\'))
                if (part.Length != 0) { p = Path.Combine(p, part); yield return p; }
        }

        internal static void CheckDirectory(string path)
        {
            foreach (string p in Chain(Local(path)))
            {
                FileAttributes f = File.GetAttributes(p);
                if ((f & (FileAttributes.Directory | Remote | FileAttributes.ReparsePoint)) != FileAttributes.Directory)
                    throw new IOException("Linked, offline or unavailable folder: " + p);
            }
        }

        internal static SafeFileHandle Open(string path, uint access, FileShare share, uint disposition)
        {
            SafeFileHandle h = CreateFile(path, access, share, IntPtr.Zero, disposition,
                Backup | OpenLink | NoRecall, IntPtr.Zero);
            if (h.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
            return h;
        }

        static DateTime Time(System.Runtime.InteropServices.ComTypes.FILETIME t)
        {
            return DateTime.FromFileTimeUtc(((long)t.dwHighDateTime << 32) | (uint)t.dwLowDateTime);
        }

        internal static Entry Read(string path, SafeFileHandle h, bool exactPath)
        {
            Info i;
            Standard s;
            if (!GetFileInformationByHandle(h, out i) ||
                !GetFileInformationByHandleEx(h, 1, out s, Marshal.SizeOf(typeof(Standard))))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            if ((i.Flags & (Remote | FileAttributes.ReparsePoint)) != 0 || s.DeletePending != 0 ||
                s.Allocation < 0 || s.Size < 0)
                throw new IOException("Unavailable or linked entry.");
            // FileCompressionInfo accounts for holes in sparse files and compressed data units.
            if (s.Directory == 0 && (i.Flags & (FileAttributes.SparseFile | FileAttributes.Compressed)) != 0)
            {
                Compression storage;
                if (!GetFileInformationByHandleEx(h, 8, out storage, Marshal.SizeOf(typeof(Compression))) ||
                    storage.StoredBytes < 0) throw new IOException("Cannot verify physical size.");
                s.Allocation = storage.StoredBytes;
            }
            if (exactPath)
            {
                var name = new System.Text.StringBuilder(512);
                uint n = GetFinalPathNameByHandle(h, name, 512, 0);
                if (n == 0 || n >= 512 || !String.Equals(name.ToString(), @"\\?\" + path, StringComparison.OrdinalIgnoreCase))
                    throw new IOException("Could not verify the original path.");
            }
            return new Entry { Path = path, Length = s.Size, Allocated = s.Allocation, Attributes = i.Flags,
                Id = (i.IndexHigh | i.IndexLow) == 0 ? null :
                    i.Volume.ToString("X8") + i.IndexHigh.ToString("X8") + i.IndexLow.ToString("X8"),
                Links = i.Links, Written = Time(i.Written), Created = Time(i.Created), Accessed = Time(i.Access) };
        }

        internal static Entry Inspect(string path, bool exact)
        {
            using (SafeFileHandle h = Open(path, 0x80, FileShare.ReadWrite | FileShare.Delete, 3))
                return Read(path, h, exact);
        }

        internal static void NoExtraStreams(string path)
        {
            StreamData data;
            IntPtr find = FindFirstStreamW(path, 0, out data, 0);
            if (find == new IntPtr(-1)) throw new IOException("Cannot verify file streams.");
            try
            {
                if (data.Name != "::$DATA" || FindNextStreamW(find, out data) || Marshal.GetLastWin32Error() != 38)
                    throw new IOException("Additional or unverifiable streams. Review only.");
            }
            finally { FindClose(find); }
        }

        internal static bool Expected(Exception ex)
        {
            return ex is IOException || ex is UnauthorizedAccessException || ex is Win32Exception ||
                ex is ArgumentException || ex is NotSupportedException || ex is System.Security.SecurityException;
        }
    }
}
