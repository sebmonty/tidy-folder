import Foundation

public enum RenameCollisionStrategy: Equatable {
    case fail
    case useUniqueName
}

public enum FileNameSanitizer {
    public static func sanitizedFileStem(
        _ value: String,
        fallback: String = ""
    ) -> String {
        var sanitized = value.trimmingCharacters(in: .whitespacesAndNewlines)

        for invalidCharacter in ["/", ":", "\0", "\n", "\r", "\t"] {
            sanitized = sanitized.replacingOccurrences(of: invalidCharacter, with: "-")
        }

        while sanitized.contains("--") {
            sanitized = sanitized.replacingOccurrences(of: "--", with: "-")
        }

        sanitized = sanitized.trimmingCharacters(in: .whitespacesAndNewlines)
        let onlyDotsOrSpaces = sanitized.trimmingCharacters(
            in: CharacterSet(charactersIn: ". ")
        ).isEmpty

        if sanitized.isEmpty || sanitized == "." || sanitized == ".." || onlyDotsOrSpaces {
            return fallback
        }

        return sanitized
    }

    public static func sanitizedFileName(
        _ value: String,
        fallback: String = "Untitled"
    ) -> String {
        let sanitized = sanitizedFileStem(value, fallback: fallback)
        return sanitized.isEmpty ? fallback : sanitized
    }

    public static func validatedFileName(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\0")) == nil else {
            throw FileActionError.invalidFileName(value)
        }
        return trimmed
    }
}

public struct FileRenameResult: Equatable {
    public var originalURL: URL
    public var renamedURL: URL
    public var ledgerEntry: ActionLedgerEntry?

    public init(
        originalURL: URL,
        renamedURL: URL,
        ledgerEntry: ActionLedgerEntry? = nil
    ) {
        self.originalURL = originalURL
        self.renamedURL = renamedURL
        self.ledgerEntry = ledgerEntry
    }
}

public final class FileRenameHelper {
    private let fileManager: FileManager
    private let ledger: FileActionLedger?

    public init(
        fileManager: FileManager = .default,
        ledger: FileActionLedger? = nil
    ) {
        self.fileManager = fileManager
        self.ledger = ledger
    }

    public func destinationURL(
        forRenaming sourceURL: URL,
        toFileName proposedFileName: String
    ) throws -> URL {
        try validateFileURL(sourceURL)
        let fileName = try FileNameSanitizer.validatedFileName(proposedFileName)
        return sourceURL
            .deletingLastPathComponent()
            .appendingPathComponent(fileName, isDirectory: false)
            .standardizedFileURL
    }

    public func uniqueDestinationURL(
        for sourceURL: URL,
        proposedFileName: String
    ) throws -> URL {
        let initialURL = try destinationURL(forRenaming: sourceURL, toFileName: proposedFileName)
        if initialURL.fileActionStoragePath == sourceURL.fileActionStoragePath ||
            !fileManager.fileExists(atPath: initialURL.path) {
            return initialURL
        }

        let directoryURL = initialURL.deletingLastPathComponent()
        let fileExtension = initialURL.pathExtension
        let stem = initialURL.deletingPathExtension().lastPathComponent

        for index in 1...999 {
            let candidateName: String
            if fileExtension.isEmpty {
                candidateName = "\(stem) (\(index))"
            } else {
                candidateName = "\(stem) (\(index)).\(fileExtension)"
            }

            let candidateURL = directoryURL.appendingPathComponent(
                candidateName,
                isDirectory: false
            )
            if candidateURL.fileActionStoragePath == sourceURL.fileActionStoragePath ||
                !fileManager.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
        }

        throw FileActionError.unableToCreateUniqueDestination(initialURL)
    }

    public func renameItem(
        at sourceURL: URL,
        toFileName proposedFileName: String,
        collisionStrategy: RenameCollisionStrategy = .fail
    ) throws -> FileRenameResult {
        let destinationURL: URL

        do {
            try validateFileURL(sourceURL)
            guard fileManager.fileExists(atPath: sourceURL.path) else {
                throw FileActionError.missingSource(sourceURL)
            }

            switch collisionStrategy {
            case .fail:
                destinationURL = try self.destinationURL(
                    forRenaming: sourceURL,
                    toFileName: proposedFileName
                )
                if destinationURL.fileActionStoragePath != sourceURL.fileActionStoragePath &&
                    fileManager.fileExists(atPath: destinationURL.path) {
                    throw FileActionError.destinationExists(destinationURL)
                }
            case .useUniqueName:
                destinationURL = try self.uniqueDestinationURL(
                    for: sourceURL,
                    proposedFileName: proposedFileName
                )
            }

            guard destinationURL.fileActionStoragePath != sourceURL.fileActionStoragePath else {
                let entry = recordLedger(
                    action: .rename,
                    sourceURL: sourceURL,
                    destinationURL: destinationURL,
                    status: .skipped,
                    message: "Source already has the requested name"
                )
                return FileRenameResult(
                    originalURL: sourceURL,
                    renamedURL: destinationURL,
                    ledgerEntry: entry
                )
            }

            try fileManager.moveItem(at: sourceURL, to: destinationURL)
        } catch {
            recordFailure(action: .rename, sourceURL: sourceURL, error: error)
            throw error
        }

        let entry = recordLedger(
            action: .rename,
            sourceURL: sourceURL,
            destinationURL: destinationURL,
            status: .succeeded
        )
        return FileRenameResult(
            originalURL: sourceURL,
            renamedURL: destinationURL,
            ledgerEntry: entry
        )
    }

    private func recordLedger(
        action: ActionLedgerKind,
        sourceURL: URL,
        destinationURL: URL? = nil,
        status: ActionLedgerStatus,
        message: String? = nil
    ) -> ActionLedgerEntry? {
        guard let ledger else {
            return nil
        }

        return try? ledger.record(
            action: action,
            sourceURL: sourceURL,
            destinationURL: destinationURL,
            status: status,
            message: message
        )
    }

    private func recordFailure(
        action: ActionLedgerKind,
        sourceURL: URL,
        error: Error
    ) {
        _ = recordLedger(
            action: action,
            sourceURL: sourceURL,
            status: .failed,
            message: error.localizedDescription
        )
    }
}

public struct FileTrashResult: Equatable {
    public var originalURL: URL
    public var trashedURL: URL
    public var ledgerEntry: ActionLedgerEntry?

    public init(
        originalURL: URL,
        trashedURL: URL,
        ledgerEntry: ActionLedgerEntry? = nil
    ) {
        self.originalURL = originalURL
        self.trashedURL = trashedURL
        self.ledgerEntry = ledgerEntry
    }
}

public final class FileTrashHelper {
    private let fileManager: FileManager
    private let ledger: FileActionLedger?
    private let protectionStore: ProtectionMarkerStore?

    public init(
        fileManager: FileManager = .default,
        ledger: FileActionLedger? = nil,
        protectionStore: ProtectionMarkerStore? = nil
    ) {
        self.fileManager = fileManager
        self.ledger = ledger
        self.protectionStore = protectionStore
    }

    public func moveItemToTrash(
        at sourceURL: URL,
        allowProtectedItems: Bool = false
    ) throws -> FileTrashResult {
        let trashedURL: URL

        do {
            try validateFileURL(sourceURL)
            guard fileManager.fileExists(atPath: sourceURL.path) else {
                throw FileActionError.missingSource(sourceURL)
            }

            if !allowProtectedItems,
               let marker = try protectionStore?.marker(for: sourceURL),
               marker.blocksDestructiveActions {
                throw FileActionError.blockedByProtection(sourceURL)
            }

            trashedURL = try trashItem(at: sourceURL)
        } catch {
            let status: ActionLedgerStatus = {
                if case FileActionError.blockedByProtection = error {
                    return .skipped
                }
                return .failed
            }()
            _ = recordLedger(
                action: .moveToTrash,
                sourceURL: sourceURL,
                status: status,
                message: error.localizedDescription
            )
            throw error
        }

        let entry = recordLedger(
            action: .moveToTrash,
            sourceURL: sourceURL,
            destinationURL: trashedURL,
            status: .succeeded
        )
        return FileTrashResult(
            originalURL: sourceURL,
            trashedURL: trashedURL,
            ledgerEntry: entry
        )
    }

    private func recordLedger(
        action: ActionLedgerKind,
        sourceURL: URL,
        destinationURL: URL? = nil,
        status: ActionLedgerStatus,
        message: String? = nil
    ) -> ActionLedgerEntry? {
        guard let ledger else {
            return nil
        }

        return try? ledger.record(
            action: action,
            sourceURL: sourceURL,
            destinationURL: destinationURL,
            status: status,
            message: message
        )
    }

    private func trashItem(at sourceURL: URL) throws -> URL {
        #if os(macOS)
        var resultingURL: NSURL?
        try fileManager.trashItem(at: sourceURL, resultingItemURL: &resultingURL)
        return (resultingURL as URL?) ?? sourceURL
        #else
        let trashDirectoryURL = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash", isDirectory: true)
        try fileManager.createDirectory(
            at: trashDirectoryURL,
            withIntermediateDirectories: true
        )

        let destinationURL = try uniqueDestinationInDirectory(
            trashDirectoryURL,
            fileName: sourceURL.lastPathComponent
        )
        try fileManager.moveItem(at: sourceURL, to: destinationURL)
        return destinationURL
        #endif
    }

    private func uniqueDestinationInDirectory(
        _ directoryURL: URL,
        fileName: String
    ) throws -> URL {
        let initialURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)
        if !fileManager.fileExists(atPath: initialURL.path) {
            return initialURL
        }

        let fileExtension = initialURL.pathExtension
        let stem = initialURL.deletingPathExtension().lastPathComponent

        for index in 1...999 {
            let candidateName: String
            if fileExtension.isEmpty {
                candidateName = "\(stem) (\(index))"
            } else {
                candidateName = "\(stem) (\(index)).\(fileExtension)"
            }

            let candidateURL = directoryURL.appendingPathComponent(
                candidateName,
                isDirectory: false
            )
            if !fileManager.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
        }

        throw FileActionError.unableToCreateUniqueDestination(initialURL)
    }
}
