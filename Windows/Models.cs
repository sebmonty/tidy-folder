using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Xml;

namespace TidyFolder
{
    internal sealed class Model
    {
        internal string Path, Name, Note;
        internal long Bytes, Shared, Unique;
        internal int Count;
        internal DateTime Written, Accessed;
        internal bool Complete;
        internal readonly HashSet<string> Keys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    }

    internal sealed class Store
    {
        [DataContract]
        sealed class Layer
        {
            [DataMember(Name = "digest", IsRequired = true)] public string Digest { get; set; }
            [DataMember(Name = "size", IsRequired = true)] public long Size { get; set; }
        }

        [DataContract]
        sealed class Manifest
        {
            [DataMember(Name = "config", IsRequired = true)] public Layer Config { get; set; }
            [DataMember(Name = "layers", IsRequired = true)] public Layer[] Layers { get; set; }
        }

        readonly string root;
        internal bool HasManifests, Incomplete;
        readonly Dictionary<string, Entry> blobs = new Dictionary<string, Entry>(StringComparer.OrdinalIgnoreCase);
        readonly List<Entry> manifests = new List<Entry>();

        internal Store(string path) { root = path; }

        internal void Observe(string branch, Entry file)
        {
            if (file.Links != 1 || file.Id == null) { Incomplete = true; return; }
            if (branch == "manifests")
            {
                if (manifests.Count >= 4096) Incomplete = true;
                else manifests.Add(file);
            }
            else
            {
                string key = Path.GetFileName(file.Path);
                if (!Regex.IsMatch(key, @"^sha256-[0-9a-f]{64}$") || blobs.ContainsKey(key) ||
                    !String.Equals(Path.GetDirectoryName(file.Path), Path.Combine(root, "blobs"), StringComparison.OrdinalIgnoreCase))
                    Incomplete = true;
                else blobs.Add(key, file);
            }
        }

        void Parse(Entry entry, Model row)
        {
            if (entry.Length <= 0 || entry.Length > 1024 * 1024) throw new InvalidDataException();
            Disk.CheckDirectory(Path.GetDirectoryName(entry.Path));
            using (var handle = Disk.Open(entry.Path, 0x80000000, FileShare.Read, 3))
            {
                if (!entry.Matches(Disk.Read(entry.Path, handle, true))) throw new IOException();
                using (var file = new FileStream(handle, FileAccess.Read))
                using (var reader = JsonReaderWriterFactory.CreateJsonReader(file, new XmlDictionaryReaderQuotas()))
                {
                    var serializer = new DataContractJsonSerializer(typeof(Manifest));
                    Manifest m = (Manifest)serializer.ReadObject(reader);
                    if (m == null || m.Layers == null || m.Layers.Length == 0) throw new InvalidDataException();
                    foreach (Layer layer in m.Layers.Concat(new Layer[] { m.Config }))
                    {
                        if (layer == null || layer.Digest == null || !Regex.IsMatch(layer.Digest, @"^sha256:[0-9a-f]{64}\z"))
                            throw new InvalidDataException();
                        string key = layer.Digest.Replace(':', '-');
                        Entry blob;
                        if (!blobs.TryGetValue(key, out blob) || blob.Length != layer.Size)
                            Incomplete = true;
                        else row.Keys.Add(key);
                    }
                }
            }
        }

        internal List<Model> Resolve(CancellationToken token)
        {
            var rows = new List<Model>();
            if (blobs.Count == 0 && !Path.GetFileName(root).Equals("models", StringComparison.OrdinalIgnoreCase) &&
                !String.Equals(root, Environment.GetEnvironmentVariable("OLLAMA_MODELS"), StringComparison.OrdinalIgnoreCase))
                return rows;
            if (!HasManifests || manifests.Count == 0 || blobs.Count == 0) Incomplete = true;
            var refs = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            foreach (Entry entry in manifests)
            {
                token.ThrowIfCancellationRequested();
                string relative = entry.Path.Substring(Path.Combine(root, "manifests").Length + 1);
                var row = new Model { Path = entry.Path, Name = relative, Written = entry.Written, Accessed = entry.Accessed };
                try { Parse(entry, row); }
                catch (Exception ex)
                {
                    if (!Disk.Expected(ex) && !(ex is SerializationException) && !(ex is XmlException) &&
                        !(ex is InvalidDataException) && !(ex is FormatException) && !(ex is OverflowException)) throw;
                    Incomplete = true;
                    row.Note = "Unreadable or malformed manifest. ";
                }
                foreach (string key in row.Keys)
                {
                    int count;
                    refs.TryGetValue(key, out count);
                    refs[key] = count + 1;
                }
                rows.Add(row);
            }
            var total = new Model { Path = root, Name = "Store total (distinct blobs)", Complete = !Incomplete };
            foreach (var pair in blobs)
            {
                int count;
                refs.TryGetValue(pair.Key, out count);
                Add(total, pair.Value, count);
            }
            foreach (Model row in rows)
            {
                row.Complete = !Incomplete;
                foreach (string key in row.Keys) Add(row, blobs[key], refs[key]);
            }
            rows.Insert(0, total);
            return rows;
        }

        static void Add(Model row, Entry blob, int refs)
        {
            row.Count++;
            row.Bytes += blob.Allocated;
            if (refs > 1) row.Shared += blob.Allocated;
            if (refs == 1 && row.Complete) row.Unique += blob.Allocated;
            if (blob.Accessed > row.Accessed) row.Accessed = blob.Accessed;
            if (blob.Written > row.Written) row.Written = blob.Written;
        }
    }
}
