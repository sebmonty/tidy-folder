import Darwin
import Foundation

/// One metadata observation. Inventory paths are intentionally verbatim; enable only with consent.
public struct ScanInventoryEntry: Codable, Sendable {
    public let kind: String
    public let path: String
    public let allocatedBytes: Int64?
    public let modified: Date?
    public let accessed: Date?
    public let note: String?

    public init(kind: String, path: String, allocatedBytes: Int64?, modified: Date?,
                accessed: Date?, note: String?) {
        self.kind = kind
        self.path = path
        self.allocatedBytes = allocatedBytes
        self.modified = modified
        self.accessed = accessed
        self.note = note
    }
}

public enum ScanInventoryError: LocalizedError {
    case closed, lowSpace, stagingChanged, notLocal

    public var errorDescription: String? {
        switch self {
        case .closed: "The inventory writer is already closed."
        case .lowSpace: "The inventory was not saved. At least 1 GiB must remain available."
        case .stagingChanged: "The inventory staging file changed. No inventory was published."
        case .notLocal: "Choose an inventory destination on a local disk."
        }
    }
}

/// Synchronous for a detached walker. All mutable state and descriptor access are under lock.
/// Any append/finish failure is terminal. A completed destination is never unlinked by this writer.
public final class ScanInventoryWriter: @unchecked Sendable {
    /// Destination and staging URL first, followed by equivalent path spellings for the walker.
    public let exclusionURLs: [URL]
    /// Precomputed path spellings for a path-based walker; comparing these does not require I/O per entry.
    public let excludedPaths: Set<String>

    private static let bufferSize = 128 * 1024
    private static let reserve: UInt64 = 1 << 30
    private static let checkInterval = 16 << 20
    private let lock = NSLock()
    private let encoder = JSONEncoder()
    private let availableBytes: @Sendable (Int32) throws -> UInt64
    private let destinationName: String
    private let stagingName: String
    private var directory: Int32 = -1
    private var file: Int32 = -1
    private var budget = 0
    private var buffer = Data()

    public convenience init(destination: URL) throws {
        try self.init(destination: destination, availableBytes: Self.diskAvailable)
    }

    internal init(destination: URL, availableBytes: @escaping @Sendable (Int32) throws -> UInt64) throws {
        guard destination.isFileURL, [nil, "", "localhost"].contains(destination.host),
              !destination.path.utf8.contains(0), !destination.hasDirectoryPath,
              !["", "/", ".", ".."].contains(destination.lastPathComponent) else {
            throw ScanInventoryError.notLocal
        }
        let parent = destination.deletingLastPathComponent()
        destinationName = destination.lastPathComponent
        stagingName = ".tidy-inventory-\(UUID().uuidString).partial"
        let outputURLs = [destination, parent.appendingPathComponent(stagingName, isDirectory: false)]
        excludedPaths = Self.exclusions(for: outputURLs, parent: parent)
        exclusionURLs = outputURLs + excludedPaths.subtracting(outputURLs.map(\.path)).sorted()
            .map { URL(fileURLWithPath: $0, isDirectory: false) }
        self.availableBytes = availableBytes
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.withoutEscapingSlashes]

        directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw Self.systemError() }
        do {
            var fs = statfs()
            guard fstatfs(directory, &fs) == 0 else { throw Self.systemError() }
            guard fs.f_flags & UInt32(MNT_LOCAL) != 0 else { throw ScanInventoryError.notLocal }
            var info = stat()
            guard fstatat(directory, destinationName, &info, AT_SYMLINK_NOFOLLOW) != 0 else {
                throw POSIXError(.EEXIST)
            }
            guard errno == ENOENT else { throw Self.systemError() }
            file = openat(directory, stagingName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard file >= 0 else { throw Self.systemError() }
            guard fchmod(file, 0o600) == 0, fstat(file, &info) == 0 else { throw Self.systemError() }
            guard info.st_mode & 0o777 == 0o600 else { throw POSIXError(.EACCES) }
            try refreshBudget()
            buffer.reserveCapacity(Self.bufferSize)
        } catch {
            closeFiles(discard: true)
            throw error
        }
    }

    deinit { closeFiles(discard: true) }

    public func append(_ entry: ScanInventoryEntry) throws {
        try lock.withLock {
            guard file >= 0 else { throw ScanInventoryError.closed }
            do {
                let line = try encoder.encode(entry)
                if line.count >= Self.bufferSize - buffer.count { try flush() }
                if line.count >= Self.bufferSize {
                    try writeData(line)
                } else {
                    buffer.append(line)
                }
                buffer.append(0x0A)
            } catch {
                closeFiles(discard: true)
                throw error
            }
        }
    }

    public func finish() throws {
        try lock.withLock {
            guard file >= 0 else { throw ScanInventoryError.closed }
            do {
                try refreshBudget()
                try flush()
                guard fsync(file) == 0 else { throw Self.systemError() }
                guard stagingMatches() else { throw ScanInventoryError.stagingChanged }
                // This must be one operation: an intervening file, directory or symlink wins.
                guard renameatx_np(directory, stagingName, directory, destinationName, UInt32(RENAME_EXCL)) == 0
                else { throw Self.systemError() }
                closeFiles(discard: false)
            } catch {
                closeFiles(discard: true)
                throw error
            }
        }
    }

    public func abort() { lock.withLock { closeFiles(discard: true) } }

    private func stagingMatches() -> Bool {
        var ours = stat(), named = stat()
        return fstat(file, &ours) == 0 &&
            fstatat(directory, stagingName, &named, AT_SYMLINK_NOFOLLOW) == 0 &&
            ours.st_dev == named.st_dev && ours.st_ino == named.st_ino
    }

    private func closeFiles(discard: Bool) {
        if file >= 0 {
            if discard, stagingMatches() { _ = unlinkat(directory, stagingName, 0) }
            _ = close(file)
            file = -1
        }
        if directory >= 0 {
            _ = close(directory)
            directory = -1
        }
        buffer = Data()
    }

    private static func systemError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    private static func exclusions(for urls: [URL], parent: URL) -> Set<String> {
        var parents = Set([parent.path, parent.standardizedFileURL.path])
        if let physical = realpath(parent.path, nil) {
            defer { free(physical) }
            parents.insert(String(cString: physical))
        }
        let backing = "/System/Volumes/Data"
        var selected = stat()
        if stat(parent.path, &selected) == 0 {
            for path in Array(parents) {
                let visible = path.hasPrefix(backing + "/") ? String(path.dropFirst(backing.count)) : path
                var spellings = [visible]
                if visible.hasPrefix("/private/") { spellings.append(String(visible.dropFirst("/private".count))) }
                for alias in spellings + spellings.map({ backing + $0 }) {
                    var other = stat()
                    if stat(alias, &other) == 0, selected.st_dev == other.st_dev, selected.st_ino == other.st_ino {
                        parents.insert(alias)
                    }
                }
            }
        }
        return Set(parents.flatMap { path in
            urls.map { URL(fileURLWithPath: path, isDirectory: true)
                    .appendingPathComponent($0.lastPathComponent, isDirectory: false).path }
        })
    }

    private static func diskAvailable(_ fd: Int32) throws -> UInt64 {
        var fs = statfs()
        guard fstatfs(fd, &fs) == 0 else { throw systemError() }
        let (bytes, overflow) = UInt64(fs.f_bavail).multipliedReportingOverflow(by: UInt64(fs.f_bsize))
        return overflow ? .max : bytes
    }

    private func refreshBudget() throws {
        let free = try availableBytes(file)
        guard free >= Self.reserve else { throw ScanInventoryError.lowSpace }
        budget = Int(min(UInt64(Self.checkInterval), free - Self.reserve))
    }

    private func flush() throws {
        guard !buffer.isEmpty else { return }
        try writeData(buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    private func writeData(_ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                if budget == 0 { try refreshBudget() }
                guard budget > 0 else { throw ScanInventoryError.lowSpace }
                let count = Darwin.write(file, base.advanced(by: offset), min(budget, bytes.count - offset))
                if count == -1, errno == EINTR { continue }
                guard count > 0 else { throw count < 0 ? Self.systemError() : POSIXError(.EIO) }
                budget -= count
                offset += count
            }
        }
    }
}
