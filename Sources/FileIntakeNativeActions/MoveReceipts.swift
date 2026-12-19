import Darwin
import FileIntakeNativeCore
import Foundation

public enum ReceiptError: LocalizedError {
    case stale, protectedPath, unavailable, uncertain, incomplete

    public var errorDescription: String? {
        switch self {
        case .stale: "Cannot verify this item against the scan. Rescan before continuing."
        case .protectedPath: "The item, its parent, or its contents are protected."
        case .unavailable: "Cannot verify the Trash item or its original location. Nothing was restored."
        case .uncertain: "The move could not be verified. Check both locations before retrying."
        case .incomplete: "The action may have completed, but its final receipt could not be saved. Check both locations."
        }
    }
}

private func pathKey(_ path: String) -> String {
    var path = (path as NSString).standardizingPath.precomposedStringWithCanonicalMapping.lowercased()
    let data = "/system/volumes/data"
    if path == data { return "/" }
    if path.hasPrefix(data + "/") { path.removeFirst(data.count) }
    for alias in ["/tmp", "/var", "/etc"] where path == alias || path.hasPrefix(alias + "/") {
        return "/private" + path
    }
    return path
}

func samePath(_ a: String, _ b: String) -> Bool { pathKey(a) == pathKey(b) }

private func overlaps(_ a: String, _ b: String) -> Bool {
    let x = pathKey(a), y = pathKey(b)
    return x == "/" || y == "/" || x == y || x.hasPrefix(y + "/") || y.hasPrefix(x + "/")
}

private func inspect(_ path: String) throws -> stat {
    guard path.hasPrefix("/"), !path.contains("\0"),
          !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
          samePath(URL(fileURLWithPath: path).resolvingSymlinksInPath().path, path) else {
        throw ReceiptError.stale
    }
    var info = stat()
    guard lstat(path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0,
          info.st_mode & S_IFMT == S_IFDIR || (info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1)
    else { throw ReceiptError.stale }
    return info
}

private func matchesObject(_ lhs: ScanIdentity, _ rhs: ScanIdentity) -> Bool {
    lhs.device == rhs.device && lhs.inode == rhs.inode
}

func verifyRecord(_ record: FileRecord) throws {
    let info = try inspect(record.path)
    let url = URL(fileURLWithPath: record.path)
    let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
    guard !record.tags.contains("dataless"), record.scanIdentity == ScanIdentity(info), record.name == url.lastPathComponent,
          samePath(record.parentPath, url.deletingLastPathComponent().path),
          abs(record.modifiedAt.timeIntervalSince1970 - modified) < 0.000_001,
          info.st_mode & S_IFMT == S_IFDIR ? record.isPackage : info.st_size == record.sizeBytes
    else { throw ReceiptError.stale }
}

// Bind the checked destination directory to the rename, even if its path is
// replaced after the check. RENAME_EXCL also rejects dangling symlinks.
func exclusiveMove(_ from: URL, _ to: URL, expected: ScanIdentity, parent: ScanIdentity? = nil) throws {
    let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    let source = open(from.deletingLastPathComponent().path, flags)
    guard source >= 0 else { throw ReceiptError.stale }
    defer { close(source) }
    let destination = open(to.deletingLastPathComponent().path, flags)
    guard destination >= 0 else { throw ReceiptError.unavailable }
    defer { close(destination) }
    var info = stat()
    if let parent {
        guard fstat(destination, &info) == 0, matchesObject(ScanIdentity(info), parent) else {
            throw ReceiptError.unavailable
        }
    }
    guard fstatat(source, from.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0,
          ScanIdentity(info) == expected else { throw ReceiptError.stale }
    guard renameatx_np(source, from.lastPathComponent, destination, to.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

private func isAbsent(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) != 0 && errno == ENOENT
}

private func freeBytes(_ folder: URL) -> Int64? {
    let attributes = try? FileManager.default.attributesOfFileSystem(forPath: folder.path)
    return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
}

extension FileActionStore {
    func verifyProtection(_ record: FileRecord, state: ProtectionState, renaming: Bool) throws {
        if record.valueLevel == .neverDelete { throw ProtectionIntegrityError.neverDelete(record.path) }
        try verifyUnprotected(record.path, state: state, migrating: renaming)
        if !renaming && (record.valueLevel == .valuable || record.tags.contains("kept") ||
                         record.suggestedAction == .protect) { throw ReceiptError.protectedPath }
        try verifyRecord(record)
    }

    func verifyUnprotected(_ path: String, state: ProtectionState, migrating: Bool = false) throws {
        if state.neverDeletePaths.contains(where: { overlaps(path, $0) }) {
            throw ProtectionIntegrityError.neverDelete(path)
        }
        var own = [supportDirectory.path, supportDirectory.resolvingSymlinksInPath().path]
        if let executable = Bundle.main.executableURL { own.append(executable.path) }
        if Bundle.main.bundleURL.pathExtension == "app" { own.append(Bundle.main.bundleURL.path) }
        guard !own.contains(where: { overlaps(path, $0) }),
              !state.keptPaths.union(state.valuablePaths).contains(where: {
                  overlaps(path, $0) && !(migrating && samePath(path, $0))
              }) else { throw ReceiptError.protectedPath }
    }

    func performMove(kind: FileActionKind, record: FileRecord, destination: URL? = nil,
                     move: () throws -> URL?) throws -> URL? {
        guard let identity = record.scanIdentity else { throw ReceiptError.stale }
        var entry = FileActionLedgerEntry(kind: kind, originalPath: record.path, resultingPath: destination?.path)
        entry.sizeBytes = record.sizeBytes
        entry.allocatedBytes = record.allocatedBytes
        return try journalMove(entry, expected: identity) {
            try verifyRecord(record)
            return try move()
        }
    }

    private func journalMove(_ entry: FileActionLedgerEntry, expected: ScanIdentity,
                             move: () throws -> URL?) throws -> URL? {
        let parent = URL(fileURLWithPath: entry.originalPath).deletingLastPathComponent()
        var intent = entry
        intent.operationID = UUID()
        intent.originalParentIdentity = ScanIdentity(try inspect(parent.path))
        intent.outcome = .intent
        intent.beforeBytes = freeBytes(parent)
        try appendLedger(intent)

        var result = intent
        result.id = UUID()
        let destination: URL?
        do {
            destination = try move()
        } catch {
            // Some APIs can throw after changing the filesystem. Only classify an
            // unchanged source as a definite failure.
            result.outcome = (try? ScanIdentity(inspect(entry.originalPath))) == expected ? .failed : .unknown
            result.note = error.localizedDescription
            result.afterBytes = freeBytes(parent)
            result.date = Date()
            do { try appendLedger(result) }
            catch { throw ReceiptError.incomplete }
            if result.outcome == .unknown { throw ReceiptError.uncertain }
            throw error
        }
        result.resultingPath = destination?.path
        result.date = Date()
        result.afterBytes = freeBytes(parent)
        if isAbsent(entry.originalPath), let destination,
           let info = try? inspect(destination.path), matchesObject(ScanIdentity(info), expected) {
            result.resultIdentity = ScanIdentity(info)
            result.outcome = .confirmed
        } else {
            result.outcome = .unknown
            result.note = ReceiptError.uncertain.localizedDescription
        }
        do { try appendLedger(result) }
        catch { throw ReceiptError.incomplete }
        guard result.outcome == .confirmed else { throw ReceiptError.uncertain }
        return destination
    }

    private func checkedRestore(_ entry: FileActionLedgerEntry) throws -> (URL, URL, ScanIdentity) {
        guard entry.kind == .moveToTrash, entry.outcome == .confirmed,
              let path = entry.resultingPath, let identity = entry.resultIdentity,
              let parent = entry.originalParentIdentity, entry.originalPath.hasPrefix("/"),
              !entry.originalPath.contains("\0"), path.hasPrefix("/"), !path.contains("\0")
        else { throw ReceiptError.unavailable }
        let source = URL(fileURLWithPath: path)
        let trash = source.deletingLastPathComponent()
        let destination = URL(fileURLWithPath: entry.originalPath)
        let folder = destination.deletingLastPathComponent()
        guard trash.lastPathComponent == ".Trash" ||
                (trash.lastPathComponent == String(getuid()) && trash.deletingLastPathComponent().lastPathComponent == ".Trashes"),
              let sourceInfo = try? inspect(path), ScanIdentity(sourceInfo) == identity,
              let folderInfo = try? inspect(folder.path), folderInfo.st_mode & S_IFMT == S_IFDIR,
              matchesObject(ScanIdentity(folderInfo), parent), isAbsent(entry.originalPath)
        else { throw ReceiptError.unavailable }
        let state = try loadProtectionState()
        try verifyUnprotected(path, state: state)
        try verifyUnprotected(entry.originalPath, state: state)
        return (source, destination, identity)
    }

    public func canRestore(_ entry: FileActionLedgerEntry) -> Bool {
        (try? checkedRestore(entry)) != nil
    }

    @discardableResult
    public func restore(entryID: UUID) throws -> URL {
        try Self.lock.withLock {
            let history = try loadHistory()
            guard let entry = history.entries.first(where: { $0.id == entryID }),
                  !history.entries.contains(where: { $0.restoredEntryID == entryID && $0.outcome == .confirmed })
            else { throw ReceiptError.unavailable }
            let (source, destination, identity) = try checkedRestore(entry)
            var restore = FileActionLedgerEntry(kind: .restore, originalPath: source.path, resultingPath: destination.path)
            restore.restoredEntryID = entryID
            restore.sizeBytes = entry.sizeBytes
            restore.allocatedBytes = entry.allocatedBytes
            _ = try journalMove(restore, expected: identity) {
                _ = try checkedRestore(entry)
                try exclusiveMove(source, destination, expected: identity, parent: entry.originalParentIdentity)
                return destination
            }
            return destination
        }
    }
}
