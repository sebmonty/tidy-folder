import Foundation

/// Ordinary cleanup must not edit files owned by a sync provider, Trash or a model manager.
struct ManagedPathPolicy: Sendable {
    enum Kind: String {
        case synced, trash, modelStore, dataless, renderFrame

        var reason: String {
            switch self {
            case .synced: "Read-only: changes in this synced folder can affect other devices."
            case .trash: "Read-only: this item is already in Trash."
            case .modelStore: "Read-only: manage this file through its model manager."
            case .dataless: "Read-only: this cloud file is not downloaded."
            case .renderFrame: "Read-only: possible render frame. Identical images can be intentional parts of a sequence."
            }
        }
    }

    private let customStore: String?

    init(locations: LocalModelLocations = .init()) {
        customStore = locations.environmentStore.map { FileScanner.pathKey($0.path) }
    }

    private static let syncFolders: Set<Substring> = [
        "cloudstorage", "mobile documents", "com~apple~clouddocs", "clouddocs",
        "my drive", "shared drives", "drivefs", "box sync", "box drive", ".dropbox",
        "syncthing", "proton drive", "protondrive", "nextcloud", "owncloud", "megasync"
    ]
    private static let providers = [
        "google drive", "googledrive", "googledrivefs", "dropbox", "icloud", "iclouddrive",
        "onedrive", "one drive"
    ]

    private static func isSyncFolder(_ name: Substring) -> Bool {
        if syncFolders.contains(name) { return true }
        // Account folders include GoogleDrive-email, Dropbox (Team) and OneDrive - Company.
        return providers.contains { provider in
            guard name.hasPrefix(provider) else { return false }
            guard let next = name.dropFirst(provider.count).first else { return true }
            return " -_(".contains(next)
        }
    }

    func restriction(at url: URL, isDirectory: Bool) -> Kind? {
        let folder = isDirectory ? url : url.deletingLastPathComponent()
        let parts = folder.path.lowercased().split(separator: "/")
        if parts.contains(where: { $0 == ".trash" || $0 == ".trashes" || $0 == "trash" || $0.hasPrefix(".trash-") }) {
            return .trash
        }
        if parts.contains(".ollama") { return .modelStore }
        if let customStore {
            let path = FileScanner.pathKey(folder.path)
            if customStore == "/" || path == customStore || path.hasPrefix(customStore + "/") {
                return .modelStore
            }
        }
        if parts.contains(where: Self.isSyncFolder) { return .synced }
        if !isDirectory && url.pathExtension.lowercased() == "png",
           parts.contains(where: { RenderFrames.directories.contains(String($0)) }) {
            let name = url.lastPathComponent
            if name.withCString({ RenderFrames.numberedPNG($0, length: name.utf8.count) }) { return .renderFrame }
        }

        // Recognize a relocated store even when the scan starts inside one of its branches.
        for index in parts.indices where parts[index] == "manifests" || parts[index] == "blobs" {
            if index > 0, parts[index - 1] == "models" || parts[index - 1].hasPrefix("models--") {
                return .modelStore
            }
            if parts[index] == "manifests", parts.dropFirst(index + 1).first == "registry.ollama.ai" {
                return .modelStore
            }
            if parts[index] == "blobs", url.lastPathComponent.hasPrefix("sha256-") {
                return .modelStore
            }
            var parent = folder
            for _ in index..<parts.count { parent.deleteLastPathComponent() }
            let sibling = parts[index] == "manifests" ? "blobs" : "manifests"
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: parent.appendingPathComponent(sibling, isDirectory: true).path,
                                              isDirectory: &directory), directory.boolValue {
                return .modelStore
            }
        }
        return nil
    }
}
