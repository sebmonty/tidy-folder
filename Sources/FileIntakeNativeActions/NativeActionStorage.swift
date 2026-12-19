import Foundation

public enum NativeActionStorage {
    public static let applicationName = "Tidy Folder"
    public static let protectionMarkersFileName = "protection-markers.json"
    public static let actionLedgerFileName = "action-ledger.jsonl"

    public static func applicationSupportDirectory(
        fileManager: FileManager = .default
    ) throws -> URL {
        let baseURL = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directoryURL = baseURL.appendingPathComponent(applicationName, isDirectory: true)
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        return directoryURL
    }

    public static func protectionMarkersURL(
        fileManager: FileManager = .default
    ) throws -> URL {
        try applicationSupportDirectory(fileManager: fileManager)
            .appendingPathComponent(protectionMarkersFileName, isDirectory: false)
    }

    public static func actionLedgerURL(
        fileManager: FileManager = .default
    ) throws -> URL {
        try applicationSupportDirectory(fileManager: fileManager)
            .appendingPathComponent(actionLedgerFileName, isDirectory: false)
    }

    static func ensureParentDirectory(
        for fileURL: URL,
        fileManager: FileManager
    ) throws {
        let parentURL = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: parentURL,
            withIntermediateDirectories: true
        )
    }
}

extension URL {
    var fileActionStoragePath: String {
        isFileURL ? standardizedFileURL.path : absoluteString
    }

    var fileActionDisplayPath: String {
        isFileURL ? path : absoluteString
    }
}

func validateFileURL(_ url: URL) throws {
    guard url.isFileURL else {
        throw FileActionError.sourceIsNotFileURL(url)
    }
}
