import Darwin
import FileIntakeNativeCore
import Foundation

public enum ReceiptOutcome: String, Codable, Sendable {
    case intent, confirmed, failed, unknown, cancelled
}

public typealias FinderEmptyOutcome = ReceiptOutcome

public struct ActivityHistory: Sendable {
    public let entries: [FileActionLedgerEntry]
    public let unreadableCount: Int

    public func search(_ query: String) -> [FileActionLedgerEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return entries }
        return entries.filter { entry in
            [entry.originalPath, entry.resultingPath, entry.note, entry.kind.rawValue,
             entry.title, entry.outcome?.rawValue, entry.sessionID?.uuidString,
             entry.date.formatted(), entry.sizeBytes?.description]
                .compactMap { $0 }.contains { $0.localizedStandardContains(term) }
        }
    }
}

public extension FileActionLedgerEntry {
    var title: String {
        switch kind {
        case .markValuable: "Valuable"
        case .markNeverDelete: "Never Delete"
        case .clearUserDecisions: "Clear user decisions"
        case .keep: "Keep"
        case .rename: "Rename"
        case .moveToTrash: "Move to Trash"
        case .emptyTrash: "Empty Finder Trash"
        case .archiveCopy: "Archive copy"
        case .restore: "Restore"
        }
    }

    var observedFreeSpaceChange: Int64? {
        guard let beforeBytes, let afterBytes, beforeBytes >= 0, afterBytes >= 0 else { return nil }
        return afterBytes - beforeBytes
    }
}

func validateStorageFile(_ url: URL, directory: Bool = false) throws {
    var info = stat()
    if lstat(url.path, &info) != 0 {
        if errno == ENOENT { return }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    let valid = directory ? info.st_mode & S_IFMT == S_IFDIR
        : info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1
    guard valid else { throw CocoaError(.fileReadCorruptFile) }
}

extension FileActionStore {
    private var receiptsDirectory: URL { supportDirectory.appendingPathComponent("receipts", isDirectory: true) }

    public func appendLedger(_ entry: FileActionLedgerEntry) throws {
        try Self.lock.withLock {
            var event = entry
            event.sessionID = sessionID
            var line = try encoder.encode(event)
            line.append(0x0A)
            try validateStorageFile(supportDirectory, directory: true)
            try validateStorageFile(receiptsDirectory, directory: true)
            try FileManager.default.createDirectory(at: receiptsDirectory, withIntermediateDirectories: true)
            let receipt = receiptsDirectory.appendingPathComponent(sessionID.uuidString + ".jsonl")
            // Attempt both copies even when one fails. A failed intent write stops the move.
            do {
                try append(line, to: receipt)
            } catch {
                try append(line, to: ledgerURL)
                throw error
            }
            try append(line, to: ledgerURL)
        }
    }

    private func append(_ line: Data, to url: URL) throws {
        try validateStorageFile(url)
        let fd = open(url.path, O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw CocoaError(.fileWriteNoPermission)
        }
        // Preserve a torn last line as evidence without swallowing the next valid event.
        if info.st_size > 0 {
            var last: UInt8 = 0
            guard pread(fd, &last, 1, info.st_size - 1) == 1 else { throw CocoaError(.fileReadUnknown) }
            if last != 0x0A { try handle.write(contentsOf: Data([0x0A])) }
        }
        try handle.write(contentsOf: line)
        try handle.synchronize()
    }

    public func loadHistory() throws -> ActivityHistory {
        try Self.lock.withLock {
            try validateStorageFile(supportDirectory, directory: true)
            var events: [FileActionLedgerEntry] = []
            var seen = Set<UUID>()
            var unreadable = 0
            func read(_ url: URL) {
                do {
                    try validateStorageFile(url)
                    let data = try Data(contentsOf: url)
                    for line in data.split(separator: 0x0A) {
                        guard let event = try? decoder.decode(FileActionLedgerEntry.self, from: Data(line)) else {
                            unreadable += 1
                            continue
                        }
                        if seen.insert(event.id).inserted { events.append(event) }
                    }
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    return
                } catch { unreadable += 1 }
            }
            read(ledgerURL)
            do {
                try validateStorageFile(receiptsDirectory, directory: true)
                let files = try FileManager.default.contentsOfDirectory(at: receiptsDirectory, includingPropertiesForKeys: nil)
                for file in files where file.pathExtension == "jsonl" { read(file) }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                // Existing installations may only have actions.jsonl.
            } catch { unreadable += 1 }

            let finished = Set(events.compactMap { $0.outcome == .intent ? nil : $0.operationID })
            let rows = events.reversed().compactMap { event -> FileActionLedgerEntry? in
                guard event.outcome == .intent else { return event }
                if let operation = event.operationID, finished.contains(operation) { return nil }
                var unknown = event
                unknown.outcome = .unknown
                unknown.note = "No final receipt. Check the item before retrying."
                return unknown
            }
            return ActivityHistory(entries: rows.sorted { $0.date > $1.date }, unreadableCount: unreadable)
        }
    }

    public func recordFinderOutcome(_ outcome: FinderEmptyOutcome, beforeBytes: Int64? = nil,
                                    afterBytes: Int64? = nil, note: String? = nil) throws {
        try Self.lock.withLock {
            var entry = FileActionLedgerEntry(kind: .emptyTrash, originalPath: "Finder Trash", note: note)
            entry.outcome = outcome
            entry.operationID = outcome == .intent ? UUID() : finderIntent?.operationID ?? UUID()
            entry.beforeBytes = beforeBytes ?? (outcome == .intent ? nil : finderIntent?.beforeBytes)
            entry.afterBytes = afterBytes
            try appendLedger(entry)
            finderIntent = outcome == .intent ? entry : nil
        }
    }

    public func recordArchiveCopy(record: FileRecord, destination: URL) throws {
        var entry = FileActionLedgerEntry(kind: .archiveCopy, originalPath: record.path, resultingPath: destination.path)
        entry.sizeBytes = record.sizeBytes
        entry.allocatedBytes = record.allocatedBytes
        entry.outcome = .confirmed
        try appendLedger(entry)
    }
}
