import Foundation
import FileIntakeNativeCore

public struct ProtectionState: Codable, Hashable, Sendable {
    public var valuablePaths: Set<String>
    public var neverDeletePaths: Set<String>
    public var keptPaths: Set<String>

    public init(valuablePaths: Set<String> = [], neverDeletePaths: Set<String> = [], keptPaths: Set<String> = []) {
        self.valuablePaths = valuablePaths
        self.neverDeletePaths = neverDeletePaths
        self.keptPaths = keptPaths
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        valuablePaths = try fields.decode(Set<String>.self, forKey: .valuablePaths)
        neverDeletePaths = try fields.decode(Set<String>.self, forKey: .neverDeletePaths)
        keptPaths = fields.contains(.keptPaths) ? try fields.decode(Set<String>.self, forKey: .keptPaths) : []
    }
}

public enum FileActionKind: String, Codable, Sendable {
    case markValuable
    case markNeverDelete
    case clearUserDecisions
    case rename
    case moveToTrash
    case keep
    case emptyTrash
    case archiveCopy
    case restore
}

public struct FileActionLedgerEntry: Codable, Identifiable, Sendable {
    public var id: UUID
    public var date: Date
    public var kind: FileActionKind
    public var originalPath: String
    public var resultingPath: String?
    public var note: String?
    public var sessionID: UUID?
    public var operationID: UUID?
    public var outcome: ReceiptOutcome?
    public var sizeBytes: Int64?
    public var allocatedBytes: Int64?
    public var beforeBytes: Int64?
    public var afterBytes: Int64?
    public var resultIdentity: ScanIdentity?
    public var originalParentIdentity: ScanIdentity?
    public var restoredEntryID: UUID?

    public init(kind: FileActionKind, originalPath: String, resultingPath: String? = nil, note: String? = nil) {
        self.id = UUID()
        self.date = Date()
        self.kind = kind
        self.originalPath = originalPath
        self.resultingPath = resultingPath
        self.note = note
    }
}

public enum ProtectionIntegrityError: LocalizedError {
    case unavailable(URL, Error)
    case neverDelete(String)

    public var errorDescription: String? {
        switch self {
        case let .unavailable(url, cause):
            return "Cannot verify file protection at \(url.path): \(cause.localizedDescription) Check access or restore a valid protection file before marking, renaming, or trashing files."
        case let .neverDelete(path):
            return "Cannot rename or trash \(path): it is marked Never Delete."
        }
    }
}

public final class FileActionStore {
    public let supportDirectory: URL
    private let protectionURL: URL
    let ledgerURL: URL
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    let sessionID = UUID()
    var finderIntent: FileActionLedgerEntry?
    static let lock = NSRecursiveLock()

    public convenience init(fileManager: FileManager = .default) throws {
        #if FIXTURE_QA
        guard let path = ProcessInfo.processInfo.environment["TIDY_FIXTURE_SUPPORT"] else {
            throw CocoaError(.fileNoSuchFile)
        }
        try self.init(supportDirectory: URL(fileURLWithPath: path, isDirectory: true), fileManager: fileManager)
        #else
        let appSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        try self.init(supportDirectory: appSupport.appendingPathComponent("Tidy Folder", isDirectory: true), fileManager: fileManager)
        #endif
    }

    public init(supportDirectory: URL, fileManager: FileManager = .default) throws {
        self.supportDirectory = supportDirectory
        try fileManager.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        protectionURL = supportDirectory.appendingPathComponent("protection.json")
        ledgerURL = supportDirectory.appendingPathComponent("actions.jsonl")
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    public func loadProtectionState() throws -> ProtectionState {
        do {
            try validateStorageFile(supportDirectory, directory: true)
            try validateStorageFile(protectionURL)
            let data = try Data(contentsOf: protectionURL)
            let state = try decoder.decode(ProtectionState.self, from: data)
            guard state.valuablePaths.union(state.neverDeletePaths).union(state.keptPaths)
                .allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return state
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A dangling link is an unavailable state file, not a first launch.
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: protectionURL.path)) == nil else {
                throw ProtectionIntegrityError.unavailable(protectionURL, error)
            }
            return ProtectionState()
        } catch {
            throw ProtectionIntegrityError.unavailable(protectionURL, error)
        }
    }

    fileprivate func saveProtectionState(_ state: ProtectionState) throws {
        let data = try encoder.encode(state)
        try data.write(to: protectionURL, options: [.atomic])
    }

    public func markValuable(path: String) throws -> ProtectionState {
        try mark(.markValuable, path: path)
    }

    public func markNeverDelete(path: String) throws -> ProtectionState {
        try mark(.markNeverDelete, path: path)
    }

    public func markValuable(record: FileRecord) throws -> ProtectionState {
        try mark(.markValuable, path: record.path, record: record)
    }

    public func markNeverDelete(record: FileRecord) throws -> ProtectionState {
        try mark(.markNeverDelete, path: record.path, record: record)
    }

    /// Pass the protection snapshot presented for confirmation. Inherited and
    /// automatic safeguards are not user decisions on this exact path.
    public func clearUserDecisions(record: FileRecord, expected: ProtectionState) throws -> ProtectionState {
        try Self.lock.withLock {
            var state = try loadProtectionState()
            guard state == expected else { throw ReceiptError.stale }
            try verifyRecord(record)

            let path = record.path
            var marks: [String] = []
            if state.keptPaths.remove(path) != nil { marks.append("Keep") }
            if state.valuablePaths.remove(path) != nil { marks.append("Valuable") }
            if state.neverDeletePaths.remove(path) != nil { marks.append("Never Delete") }
            guard !marks.isEmpty else { throw ReceiptError.stale }

            // Do not weaken protection if the audit trail is unavailable.
            var entry = FileActionLedgerEntry(kind: .clearUserDecisions, originalPath: path,
                                              note: marks.joined(separator: ", "))
            entry.operationID = UUID()
            entry.outcome = .intent
            entry.sizeBytes = record.sizeBytes
            entry.allocatedBytes = record.allocatedBytes
            try appendLedger(entry)

            entry.id = UUID()
            do {
                guard try loadProtectionState() == expected else { throw ReceiptError.stale }
                try verifyRecord(record)
                try saveProtectionState(state)
            } catch {
                entry.date = Date()
                entry.outcome = .failed
                entry.note = error.localizedDescription
                try? appendLedger(entry)
                throw error
            }
            entry.date = Date()
            entry.outcome = .confirmed
            do { try appendLedger(entry) }
            catch { throw ReceiptError.incomplete }
            return state
        }
    }

    fileprivate func mark(_ kind: FileActionKind, path: String, record: FileRecord? = nil) throws -> ProtectionState {
        try Self.lock.withLock {
            var state = try loadProtectionState()
            guard path.hasPrefix("/"), !path.contains("\0") else { throw ReceiptError.stale }
            if let record { try verifyRecord(record) }
            if kind == .keep { state.keptPaths.insert(path) }
            else { state.valuablePaths.insert(path) }
            if kind == .markNeverDelete { state.neverDeletePaths.insert(path) }
            try saveProtectionState(state)
            var entry = FileActionLedgerEntry(kind: kind, originalPath: path)
            entry.outcome = .confirmed
            entry.sizeBytes = record?.sizeBytes
            entry.allocatedBytes = record?.allocatedBytes
            try appendLedger(entry)
            return state
        }
    }
}

public final class FileActionService {
    private let fileManager: FileManager
    private let store: FileActionStore
    private let trash: (URL) throws -> URL?

    public init(fileManager: FileManager = .default, store: FileActionStore) {
        self.fileManager = fileManager
        self.store = store
        self.trash = { source in
            var result: NSURL?
            try fileManager.trashItem(at: source, resultingItemURL: &result)
            return result as URL?
        }
    }

    init(store: FileActionStore, trash: @escaping (URL) throws -> URL?) {
        self.fileManager = .default
        self.store = store
        self.trash = trash
    }

    public func rename(record: FileRecord, to newName: String) throws -> URL {
        try FileActionStore.lock.withLock {
            var state = try store.loadProtectionState()
            try store.verifyProtection(record, state: state, renaming: true)
            let source = URL(fileURLWithPath: record.path)
            let safeName = RenameSuggester.safeFileName(newName, fallbackExtension: source.pathExtension)
            let destination = uniqueDestination(source.deletingLastPathComponent().appendingPathComponent(safeName))
            try store.verifyUnprotected(destination.path, state: state)
            // Stage both names before moving. Even a crash between writes keeps the file protected.
            let valuable = state.valuablePaths.filter { samePath($0, record.path) }
            let kept = state.keptPaths.filter { samePath($0, record.path) }
            if !valuable.isEmpty { state.valuablePaths.insert(destination.path) }
            if !kept.isEmpty { state.keptPaths.insert(destination.path) }
            let migrating = !valuable.isEmpty || !kept.isEmpty
            if migrating { try store.saveProtectionState(state) }
            _ = try store.performMove(kind: .rename, record: record, destination: destination) {
                guard let expected = record.scanIdentity else { throw ReceiptError.stale }
                try exclusiveMove(source, destination, expected: expected)
                return destination
            }
            if migrating {
                state.valuablePaths.subtract(valuable)
                state.keptPaths.subtract(kept)
                try store.saveProtectionState(state)
            }
            return destination
        }
    }

    public func moveToTrash(record: FileRecord, revalidation: DuplicateRevalidation? = nil) throws -> URL? {
        try FileActionStore.lock.withLock {
            try store.verifyProtection(record, state: store.loadProtectionState(), renaming: false)
            return try store.performMove(kind: .moveToTrash, record: record) {
                try revalidation?.checkPaths(copy: record.path)
                return try trash(URL(fileURLWithPath: record.path))
            }
        }
    }

    public func keep(record: FileRecord) throws {
        _ = try store.mark(.keep, path: record.path, record: record)
    }

    private func uniqueDestination(_ url: URL) -> URL {
        guard fileManager.fileExists(atPath: url.path) else {
            return url
        }
        let folder = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        for index in 2..<10_000 {
            let candidateName = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            let candidate = folder.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return folder.appendingPathComponent("\(stem)-\(UUID().uuidString).\(ext)")
    }
}
