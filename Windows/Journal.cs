using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace TidyFolder
{
    internal sealed class Record
    {
        internal DateTime Time;
        internal string Action, Path, Detail;
    }

    // A single locked, append-only ledger is the source of both history and protections.
    internal sealed class Journal : IDisposable
    {
        readonly FileStream stream;
        readonly Dictionary<string, string> marks = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        internal readonly List<Record> Records = new List<Record>();
        internal readonly string DirectoryPath;
        static readonly Encoding Utf8 = new UTF8Encoding(false, true);
        string previous = "Tidy1";

        internal Journal(string folder)
        {
            DirectoryPath = Disk.Local(folder);
            if (Disk.CloudName(folder)) throw new IOException("Local storage is required.");
            Disk.CheckDirectory(Path.GetDirectoryName(DirectoryPath));
            bool first = !Directory.Exists(DirectoryPath);
            if (first) Directory.CreateDirectory(DirectoryPath);
            Disk.CheckDirectory(DirectoryPath);
            string path = Path.Combine(DirectoryPath, "history.v1");
            SafeFileHandle h = Disk.Open(path, 0xC0000000, FileShare.None, first ? 1u : 3u);
            try
            {
                Entry file = Disk.Read(path, h, true);
                if (file.Links != 1 || file.Length > 64 * 1024 * 1024 || (!first && file.Length == 0))
                    throw new IOException("Cannot verify history.");
                stream = new FileStream(h, FileAccess.ReadWrite);
                if (first) Write("Created", DirectoryPath, "");
                else
                {
                    byte[] bytes = new byte[(int)file.Length];
                    int pos = 0;
                    while (pos < bytes.Length)
                    {
                        int n = stream.Read(bytes, pos, bytes.Length - pos);
                        if (n == 0) throw new EndOfStreamException();
                        pos += n;
                    }
                    if (bytes[pos - 1] != 10) throw new IOException("Incomplete history.");
                    using (var reader = new StringReader(Utf8.GetString(bytes)))
                    {
                        string line;
                        while ((line = reader.ReadLine()) != null)
                        {
                            string[] p = line.Split('|');
                            if (p.Length != 5 || Digest(line.Substring(0, line.LastIndexOf('|'))) != p[4] ||
                                (Records.Count == 0 && p[1] != "Created"))
                                throw new IOException("Damaged history.");
                            Apply(new Record { Time = new DateTime(Int64.Parse(p[0]), DateTimeKind.Utc),
                                Action = p[1], Path = Decode(p[2]), Detail = Decode(p[3]) });
                            previous = p[4];
                        }
                    }
                }
            }
            catch { h.Dispose(); throw; }
        }

        string Digest(string data)
        {
            using (var hash = SHA256.Create())
                return Convert.ToBase64String(hash.ComputeHash(Utf8.GetBytes(previous + "|" + data)));
        }

        static string Encode(string s) { return Convert.ToBase64String(Utf8.GetBytes(s)); }
        static string Decode(string s) { return Utf8.GetString(Convert.FromBase64String(s)); }

        internal Dictionary<string, string> Snapshot()
        {
            return new Dictionary<string, string>(marks, StringComparer.OrdinalIgnoreCase);
        }

        internal static string Protection(Dictionary<string, string> data, string path)
        {
            string result = null;
            for (string p = path; p != null; p = Path.GetDirectoryName(p))
            {
                string mark;
                if (!data.TryGetValue(p, out mark)) continue;
                if (mark == "Never Delete") return mark;
                result = mark;
            }
            return result;
        }

        void Apply(Record item)
        {
            if (item.Action == "Keep" || item.Action == "Never Delete") marks[item.Path] = item.Action;
            if (item.Action == "Unprotect") marks.Remove(item.Path);
            Records.Add(item);
        }

        internal void Write(string action, string path, string detail)
        {
            var item = new Record { Time = DateTime.UtcNow, Action = action, Path = path, Detail = detail };
            string data = item.Time.Ticks + "|" + action + "|" + Encode(path) + "|" + Encode(detail);
            string digest = Digest(data);
            byte[] bytes = Utf8.GetBytes(data + "|" + digest + "\n");
            stream.Write(bytes, 0, bytes.Length);
            stream.Flush(true);
            previous = digest;
            Apply(item);
        }

        public void Dispose() { stream.Dispose(); }
    }
}
