import Foundation

public struct LocalModelLocations: Sendable {
    public let defaultStore: URL
    public let environmentStore: URL?

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        defaultStore = home.appendingPathComponent(".ollama/models", isDirectory: true)
        guard let path = environment["OLLAMA_MODELS"], path.hasPrefix("/"),
              !path.contains("\0"), path != defaultStore.path else {
            environmentStore = nil
            return
        }
        environmentStore = URL(fileURLWithPath: path, isDirectory: true)
    }
}

public struct LocalModel: Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case ollama = "Ollama"
        case gguf = "GGUF"
    }

    public var id: URL { url }
    public let url: URL
    public let name: String
    public let kind: Kind
    public let bytes: Int64
    public let sharedBytes: Int64
    public let missingFiles: Int
    public let recordedAccess: Date?

    public func daysSinceAccess(at date: Date) -> Int? {
        guard let recordedAccess, recordedAccess <= date else { return nil }
        return Int(date.timeIntervalSince(recordedAccess) / 86_400)
    }
}

public struct LocalModelInventory: Sendable {
    public let models: [LocalModel]
    public let totalBytes: Int64
    public let sharedBytes: Int64
    public let skipped: Int
    public let limited: Bool
    public let scannedAt: Date
}

// Count actual files, not digest strings: two separate stores may each hold
// their own copy. A hard link, even under another name, is still one file.
struct LocalModelLedger {
    struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    struct Payload {
        let bytes: Int64
        let access: Date?
        var references = 0
    }

    struct Entry {
        let url: URL
        let name: String
        let kind: LocalModel.Kind
        var files = Set<FileID>()
        var missing = 0
    }

    var entries: [Entry] = []
    var payloads: [FileID: Payload] = [:]

    mutating func record(_ info: stat, in entry: inout Entry) {
        let id = FileID(device: info.st_dev, inode: info.st_ino)
        guard entry.files.insert(id).inserted else { return }
        let time = info.st_atimespec
        let access = time.tv_sec > 0
            ? Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
            : nil
        payloads[id, default: Payload(bytes: info.st_size, access: access)].references += 1
    }

    func inventory(at date: Date, skipped: Int, limited: Bool) -> LocalModelInventory {
        var total: Int64 = 0
        var shared: Int64 = 0
        for file in payloads.values {
            total += file.bytes
            if file.references > 1 { shared += file.bytes }
        }
        var models = entries.map { entry -> LocalModel in
            let files: [Payload] = entry.files.compactMap { payloads[$0] }
            let times = files.compactMap(\.access).filter { $0 <= date }
            let bytes = files.reduce(Int64.zero) { $0 + $1.bytes }
            let sharedBytes = files.filter { $0.references > 1 }.reduce(Int64.zero) { $0 + $1.bytes }
            // Neither the manifest (which we read) nor mtime is usage evidence.
            let access = entry.missing == 0 && times.count == files.count ? times.max() : nil
            return LocalModel(url: entry.url, name: entry.name, kind: entry.kind,
                              bytes: bytes, sharedBytes: sharedBytes,
                              missingFiles: entry.missing, recordedAccess: access)
        }
        models.sort { $0.bytes == $1.bytes ? $0.url.path < $1.url.path : $0.bytes > $1.bytes }
        return LocalModelInventory(models: models, totalBytes: total, sharedBytes: shared,
                                   skipped: skipped, limited: limited, scannedAt: date)
    }
}
