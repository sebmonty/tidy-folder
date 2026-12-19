import Foundation

public enum ArchiveCopyPolicy {
    // Metadata only. The action must also check the live file and protection store.
    public static func permits(_ record: FileRecord) -> Bool {
        guard record.scanIdentity != nil, record.sizeBytes > 0, record.allocatedBytes != 0,
              !record.isPackage, record.category != .code,
              record.valueLevel != .neverDelete, record.valueLevel != .valuable,
              record.suggestedAction != .protect, record.path.hasPrefix("/"),
              !record.tags.contains(where: { ["kept", "protected", "sensitive", "dataless", "synced"].contains($0) }),
              !record.path.contains("\0") else { return false }

        let source = URL(fileURLWithPath: record.path, isDirectory: false)
        let path = FolderReviewHint.reviewPath(source)
        let parts = record.path.split(separator: "/")
        guard parts.last == Substring(record.name), !parts.contains(where: { $0.hasPrefix(".") }),
              !path.split(separator: "/").contains(where: { component in
                  ["library", "system", "applications", "mobile documents", "cloudstorage",
                   "application support", "keychains", "mail", "messages", "backups", "recovery",
                   "never delete", "valuable", "time machine", "backups.backupdb"].contains(component)
                      || FileTypeRules.looksImportantByName(String(component))
                      || [".photoslibrary", ".app", ".bundle", ".sparsebundle"].contains(where: component.hasSuffix)
              }) else { return false }

        let blocked = ["googledrive", "google drive", "my drive", "icloud", "dropbox", "onedrive",
                       "box sync", "box drive", "syncthing", "proton drive", "nextcloud", "owncloud",
                       "password", "passphrase", "private key", "secret", "credential", "wallet",
                       "recovery phrase", "seed phrase", "seedphrase", "mnemonic", "tax return",
                       "passport", "id_rsa", "id_ed25519", "api_key", "api-key", "private_key", "private-key"]
        guard !blocked.contains(where: path.contains) else { return false }
        let ext = source.pathExtension.lowercased()
        return !["icloud", "alias", "pem", "key", "p12", "pfx", "kdb", "kdbx", "keychain",
                 "keychain-db", "backup", "sparseimage", "gpg", "env", "gdoc", "gsheet", "gslides"].contains(ext)
    }

    public static func matches(_ record: FileRecord, minimumMiB: Int, minimumDays: Int, now: Date) -> Bool {
        let large = minimumMiB > 0 && record.sizeBytes / 1_048_576 >= Int64(minimumMiB)
        let old = minimumDays > 0 && now.timeIntervalSince(record.modifiedAt) >= Double(minimumDays) * 86_400
        return large || old || (minimumMiB == 0 && minimumDays == 0)
    }
}
