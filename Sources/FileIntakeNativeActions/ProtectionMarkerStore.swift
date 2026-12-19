import Foundation

public struct ProtectionMarkerRecord: Codable, Equatable, Identifiable {
    public var id: String { filePath }
    public var filePath: String
    public var displayName: String
    public var isProtected: Bool
    public var isNeverDelete: Bool
    public var note: String?
    public var createdAt: Date
    public var updatedAt: Date

    public var blocksDestructiveActions: Bool {
        isProtected || isNeverDelete
    }

    public init(
        fileURL: URL,
        isProtected: Bool = false,
        isNeverDelete: Bool = false,
        note: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.filePath = fileURL.fileActionStoragePath
        self.displayName = fileURL.lastPathComponent
        self.isProtected = isProtected
        self.isNeverDelete = isNeverDelete
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public final class ProtectionMarkerStore {
    public let storageURL: URL

    private let fileManager: FileManager
    private let ledger: FileActionLedger?

    public init(
        storageURL: URL? = nil,
        fileManager: FileManager = .default,
        ledger: FileActionLedger? = nil
    ) throws {
        self.fileManager = fileManager
        self.ledger = ledger
        self.storageURL = try storageURL ?? NativeActionStorage.protectionMarkersURL(fileManager: fileManager)
        try NativeActionStorage.ensureParentDirectory(for: self.storageURL, fileManager: fileManager)
    }

    public func allMarkers() throws -> [ProtectionMarkerRecord] {
        try loadRecordsByPath().values.sorted {
            if $0.updatedAt == $1.updatedAt {
                return $0.filePath < $1.filePath
            }
            return $0.updatedAt > $1.updatedAt
        }
    }

    public func marker(for fileURL: URL) throws -> ProtectionMarkerRecord? {
        try validateFileURL(fileURL)
        return try loadRecordsByPath()[fileURL.fileActionStoragePath]
    }

    public func isProtected(_ fileURL: URL) throws -> Bool {
        try marker(for: fileURL)?.isProtected == true
    }

    public func isNeverDelete(_ fileURL: URL) throws -> Bool {
        try marker(for: fileURL)?.isNeverDelete == true
    }

    @discardableResult
    public func setProtected(
        _ isProtected: Bool,
        for fileURL: URL,
        note: String? = nil
    ) throws -> ProtectionMarkerRecord? {
        try updateMarker(
            for: fileURL,
            isProtected: isProtected,
            isNeverDelete: nil,
            note: note,
            ledgerAction: isProtected ? .protect : .unprotect
        )
    }

    @discardableResult
    public func setNeverDelete(
        _ isNeverDelete: Bool,
        for fileURL: URL,
        note: String? = nil
    ) throws -> ProtectionMarkerRecord? {
        try updateMarker(
            for: fileURL,
            isProtected: nil,
            isNeverDelete: isNeverDelete,
            note: note,
            ledgerAction: isNeverDelete ? .markNeverDelete : .unmarkNeverDelete
        )
    }

    public func removeMarker(for fileURL: URL) throws {
        try validateFileURL(fileURL)
        var recordsByPath = try loadRecordsByPath()
        recordsByPath.removeValue(forKey: fileURL.fileActionStoragePath)
        try save(recordsByPath: recordsByPath)
    }

    @discardableResult
    private func updateMarker(
        for fileURL: URL,
        isProtected: Bool?,
        isNeverDelete: Bool?,
        note: String?,
        ledgerAction: ActionLedgerKind
    ) throws -> ProtectionMarkerRecord? {
        try validateFileURL(fileURL)

        let key = fileURL.fileActionStoragePath
        var recordsByPath = try loadRecordsByPath()
        var record = recordsByPath[key] ?? ProtectionMarkerRecord(fileURL: fileURL)

        if let isProtected {
            record.isProtected = isProtected
        }
        if let isNeverDelete {
            record.isNeverDelete = isNeverDelete
        }
        if let note {
            record.note = note
        }
        record.displayName = fileURL.lastPathComponent
        record.updatedAt = Date()

        if record.blocksDestructiveActions {
            recordsByPath[key] = record
        } else {
            recordsByPath.removeValue(forKey: key)
        }

        try save(recordsByPath: recordsByPath)

        if let ledger {
            _ = try? ledger.record(
                action: ledgerAction,
                sourceURL: fileURL,
                status: .succeeded,
                metadata: [
                    "isProtected": String(record.isProtected),
                    "isNeverDelete": String(record.isNeverDelete)
                ]
            )
        }

        return recordsByPath[key]
    }

    private func loadRecordsByPath() throws -> [String: ProtectionMarkerRecord] {
        guard fileManager.fileExists(atPath: storageURL.path) else {
            return [:]
        }

        let data = try Data(contentsOf: storageURL)
        guard !data.isEmpty else {
            return [:]
        }

        let envelope = try Self.decoder.decode(ProtectionMarkerEnvelope.self, from: data)
        return Dictionary(uniqueKeysWithValues: envelope.markers.map { ($0.filePath, $0) })
    }

    private func save(recordsByPath: [String: ProtectionMarkerRecord]) throws {
        try NativeActionStorage.ensureParentDirectory(for: storageURL, fileManager: fileManager)

        let envelope = ProtectionMarkerEnvelope(
            version: 1,
            markers: recordsByPath.values.sorted { $0.filePath < $1.filePath }
        )
        let data = try Self.encoder.encode(envelope)
        try data.write(to: storageURL, options: [.atomic])
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

private struct ProtectionMarkerEnvelope: Codable {
    var version: Int
    var markers: [ProtectionMarkerRecord]
}
