import Foundation

public enum ActionLedgerKind: String, Codable {
    case protect
    case unprotect
    case markNeverDelete = "mark_never_delete"
    case unmarkNeverDelete = "unmark_never_delete"
    case rename
    case moveToTrash = "move_to_trash"
}

public enum ActionLedgerStatus: String, Codable {
    case succeeded
    case failed
    case skipped
}

public struct ActionLedgerEntry: Codable, Equatable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var action: ActionLedgerKind
    public var sourcePath: String
    public var destinationPath: String?
    public var status: ActionLedgerStatus
    public var message: String?
    public var metadata: [String: String]

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        action: ActionLedgerKind,
        sourcePath: String,
        destinationPath: String? = nil,
        status: ActionLedgerStatus,
        message: String? = nil,
        metadata: [String: String] = [:]
    ) {
        self.id = id
        self.timestamp = timestamp
        self.action = action
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.status = status
        self.message = message
        self.metadata = metadata
    }
}

public final class FileActionLedger {
    public let fileURL: URL

    private let fileManager: FileManager

    public init(
        fileURL: URL? = nil,
        fileManager: FileManager = .default
    ) throws {
        self.fileManager = fileManager
        self.fileURL = try fileURL ?? NativeActionStorage.actionLedgerURL(fileManager: fileManager)
        try NativeActionStorage.ensureParentDirectory(for: self.fileURL, fileManager: fileManager)
    }

    @discardableResult
    public func record(
        action: ActionLedgerKind,
        sourceURL: URL,
        destinationURL: URL? = nil,
        status: ActionLedgerStatus,
        message: String? = nil,
        metadata: [String: String] = [:],
        timestamp: Date = Date()
    ) throws -> ActionLedgerEntry {
        let entry = ActionLedgerEntry(
            timestamp: timestamp,
            action: action,
            sourcePath: sourceURL.fileActionStoragePath,
            destinationPath: destinationURL?.fileActionStoragePath,
            status: status,
            message: message,
            metadata: metadata
        )
        try append(entry)
        return entry
    }

    public func append(_ entry: ActionLedgerEntry) throws {
        try NativeActionStorage.ensureParentDirectory(for: fileURL, fileManager: fileManager)

        if !fileManager.fileExists(atPath: fileURL.path) {
            let created = fileManager.createFile(atPath: fileURL.path, contents: nil)
            guard created else {
                throw FileActionError.failedToCreateStorage(fileURL)
            }
        }

        var lineData = try Self.encoder.encode(entry)
        lineData.append(Data([0x0A]))

        let handle = try FileHandle(forWritingTo: fileURL)
        defer { handle.closeFile() }
        handle.seekToEndOfFile()
        handle.write(lineData)
    }

    public func readEntries() throws -> [ActionLedgerEntry] {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return []
        }

        let contents = try String(contentsOf: fileURL, encoding: .utf8)
        let lines = contents.components(separatedBy: .newlines)

        return try lines.enumerated().compactMap { offset, line in
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else {
                return nil
            }
            guard let data = trimmedLine.data(using: .utf8) else {
                throw FileActionError.corruptLedgerLine(fileURL, offset + 1)
            }

            do {
                return try Self.decoder.decode(ActionLedgerEntry.self, from: data)
            } catch {
                throw FileActionError.corruptLedgerLine(fileURL, offset + 1)
            }
        }
    }

    public func removeAll() throws {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return
        }
        try fileManager.removeItem(at: fileURL)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
