import Foundation

public struct StorageVolume: Identifiable, Sendable {
    public let url: URL
    public let name: String
    public let availableBytes: Int64?
    public let totalBytes: Int64?
    public var id: String { url.path }
    public var isStartup: Bool { url.path == "/" }
}

public enum StorageVolumeReader {
    public static func read() -> [StorageVolume] {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey]
        let mounts = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]
        ) ?? []
        return inventory(mounts) { url in
            // Read independently: an unavailable attribute must not discard the others.
            let name = try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName
            let free = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            let total = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity
            return (name, free.map(Int64.init), total.map(Int64.init))
        }
    }

    static func inventory(_ mounts: [URL], metadata: (URL) -> (String?, Int64?, Int64?)) -> [StorageVolume] {
        var seen = Set<String>()
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        return ([root] + mounts).compactMap { input -> StorageVolume? in
            let url = input.standardizedFileURL
            guard !url.path.hasPrefix("/System/Volumes/"), seen.insert(url.path).inserted else { return nil }
            let (name, free, total) = metadata(url)
            return StorageVolume(url: url, name: name.flatMap { $0.isEmpty ? nil : $0 }
                ?? (url.path == "/" ? "Startup Disk" : url.lastPathComponent),
                availableBytes: free.flatMap { $0 >= 0 ? $0 : nil },
                totalBytes: total.flatMap { $0 >= 0 ? $0 : nil })
        }.sorted {
            if $0.isStartup != $1.isStartup { return $0.isStartup }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}
