import Foundation

public enum FileActionError: Error, LocalizedError {
    case missingSource(URL)
    case sourceIsNotFileURL(URL)
    case invalidFileName(String)
    case destinationExists(URL)
    case blockedByProtection(URL)
    case failedToCreateStorage(URL)
    case corruptLedgerLine(URL, Int)
    case unableToCreateUniqueDestination(URL)

    public var errorDescription: String? {
        switch self {
        case .missingSource(let url):
            return "Source item does not exist: \(url.fileActionDisplayPath)"
        case .sourceIsNotFileURL(let url):
            return "Expected a file URL: \(url.absoluteString)"
        case .invalidFileName(let name):
            return "Invalid file name: \(name)"
        case .destinationExists(let url):
            return "Destination already exists: \(url.fileActionDisplayPath)"
        case .blockedByProtection(let url):
            return "Item is marked protected or never-delete: \(url.fileActionDisplayPath)"
        case .failedToCreateStorage(let url):
            return "Could not create storage file: \(url.fileActionDisplayPath)"
        case .corruptLedgerLine(let url, let line):
            return "Could not read action ledger \(url.fileActionDisplayPath) at line \(line)"
        case .unableToCreateUniqueDestination(let url):
            return "Could not create a unique destination near: \(url.fileActionDisplayPath)"
        }
    }
}
