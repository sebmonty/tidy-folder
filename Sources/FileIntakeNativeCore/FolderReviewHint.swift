import Foundation

public enum FolderReviewHint {
    public static func forURL(_ url: URL) -> String? {
        FolderReviewPolicy().hint(for: url)
    }

    // Lexical only: never resolve symlinks, open a path, or probe a Finder alias.
    static func reviewPath(_ url: URL) -> String {
        var path = url.path.precomposedStringWithCanonicalMapping.lowercased()
        if path.contains("/.") || path.contains("//") {
            var parts: [Substring] = []
            for part in path.split(separator: "/") {
                if part == ".." { _ = parts.popLast() }
                else if part != "." { parts.append(part) }
            }
            path = "/" + parts.joined(separator: "/")
        }
        let data = "/system/volumes/data"
        if path == data { return "/" }
        return path.hasPrefix(data + "/") ? String(path.dropFirst(data.count)) : path
    }
}

public struct FolderReviewPolicy: Sendable {
    private let protected: Set<String>
    private let containsProtected: Set<String>

    public init(protectedPaths: Set<String> = []) {
        let paths = Set(protectedPaths.map { FolderReviewHint.reviewPath(URL(fileURLWithPath: $0, isDirectory: false)) })
        protected = paths
        var ancestors = paths
        for path in paths {
            var ancestor = path[...]
            while let slash = ancestor.lastIndex(of: "/") {
                ancestor = ancestor[..<slash]
                ancestors.insert(ancestor.isEmpty ? "/" : String(ancestor))
            }
        }
        containsProtected = ancestors
    }

    public func hint(for url: URL) -> String? {
        let path = FolderReviewHint.reviewPath(url)
        guard permits(path) else { return nil }
        return FolderLocation(path).rule?.hint
    }

    func permits(_ path: String) -> Bool {
        guard !protected.isEmpty else { return true }
        guard !protected.contains("/"), !containsProtected.contains(path) else { return false }
        var ancestor = path[...]
        while let slash = ancestor.lastIndex(of: "/") {
            ancestor = ancestor[..<slash]
            if protected.contains(String(ancestor)) { return false }
        }
        return true
    }
}

struct FolderLocation {
    private enum Context {
        case root, volumes, users, home, library, developer, xcode, caches, derived, downloads, personal, gradle, ordinary, opaque
    }

    private var context: Context = .root
    var rule: AdviceRule?
    var inDownloads = false
    var inRenderTree = false
    var sensitive = false

    private static let system: Set<String> = [
        "system", "library", "private", "usr", "opt", "etc", "bin", "sbin", "applications",
        "var", "tmp", "cores", "dev", ".spotlight-v100", ".fseventsd", ".documentrevisions-v100",
        ".temporaryitems", "system volume information", "lost+found"
    ]
    private static let guarded: Set<String> = [
        ".git", ".svn", ".trash", ".trashes", ".timemachine", "backups.backupdb", "mobile backups", ".mobilebackups",
        "backup", "backups", "time machine backups", "time machine", "mobile documents", "cloudstorage",
        "application support", "mobilesync", "keychains", "mail", "messages", "containers",
        "group containers", "dropbox", "icloud drive", "pictures", "music", ".ssh", ".gnupg",
        "photos", "passwords", "wallets", "recovery", "tax returns", "never delete", "valuable"
    ]
    private static let libraries = [
        ".photoslibrary", ".backupbundle", ".sparsebundle", ".photolibrary", ".fcpbundle",
        ".imovielibrary", ".musiclibrary", ".migratedphotolibrary", ".aplibrary", ".logicx",
        ".band", ".xcarchive", ".backup", ".backupdb", ".timemachine", ".vmwarevm", ".pvm"
    ]
    private static let opaque = [".app", ".bundle", ".framework", ".xcodeproj", ".xcworkspace"]
    init(_ normalizedPath: String) {
        for component in normalizedPath.split(separator: "/") { self = child(String(component)) }
    }

    // Inspect just the newly encountered component, not the entire ancestry for each directory.
    func child(_ name: String) -> Self {
        var next = self
        next.rule = nil
        next.inRenderTree = false
        guard !sensitive else { return next }
        if context == .volumes {
            next.context = .root
            next.sensitive = name.contains("backup") || name.contains("time machine")
            return next
        }
        if (context == .root && Self.system.contains(name)) || (context == .users && name == "shared")
            || Self.guarded.contains(name) || FileTypeRules.looksImportantByName(name)
            || name.hasPrefix("onedrive") || name.hasPrefix("google drive") || name.hasPrefix("dropbox (")
            || name.hasSuffix(" backups") || Self.libraries.contains(where: name.hasSuffix) {
            next.sensitive = true
            return next
        }
        next.context = .opaque
        guard context != .opaque, !Self.opaque.contains(where: name.hasSuffix) else { return next }
        next.inRenderTree = inRenderTree || RenderFrames.directories.contains(name)
        switch (context, name) {
        case (.root, "volumes"): next.context = .volumes
        case (.root, "users"): next.context = .users
        case (.users, _): next.context = .home
        case (.root, "downloads"), (.home, "downloads"):
            next.inDownloads = true; next.context = .downloads; next.rule = .downloads
        case (.downloads, _): next.rule = .downloads
        case (.home, "library"): next.context = .library
        case (.library, "caches"): next.context = .caches; next.rule = .caches
        case (.caches, _): next.rule = .appCache
        case (.library, "developer"): next.context = .developer
        case (.developer, "xcode"): next.context = .xcode
        case (.xcode, "deriveddata"): next.context = .derived; next.rule = .xcode
        case (.derived, _): next.rule = .xcode
        case (.gradle, "caches"): next.rule = .gradleCaches
        case (.library, _), (.developer, _), (.xcode, _), (.gradle, _), (_, "library"), (_, "deriveddata"): break
        case (.home, "documents"), (.home, "movies"), (.home, "desktop"): next.context = .personal
        case (_, "node_modules"): next.rule = .node
        case (_, ".build"): next.rule = .swiftBuild
        case (_, ".next"): next.rule = .nextBuild
        case (_, "venv"), (_, ".venv"): next.rule = .python
        case (_, ".gradle"): next.context = .gradle
        default: next.context = .ordinary; next.rule = context == .personal ? .personal : nil
        }
        return next
    }
}
