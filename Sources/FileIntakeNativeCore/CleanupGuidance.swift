import Foundation

public enum CleanupOpportunity: Int, Sendable {
    case extraCopy, installer, archive

    public var title: String {
        switch self {
        case .extraCopy: "Check copy"
        case .installer: "Check installation"
        case .archive: "Check contents"
        }
    }

    public var guidance: String {
        switch self {
        case .extraCopy:
            "Another file has the same content hash. Review both paths before moving the extra copy. Tidy Folder checks them again and keeps a copy."
        case .installer:
            "Check that the app is installed, runs without this installer and can be downloaded again. Keep offline installers you cannot replace."
        case .archive:
            "An archive may be the only copy. Compare its contents with the extracted folder or verify a separate backup before moving it to Trash."
        }
    }
}

public extension FileRecord {
    var blocksTrash: Bool {
        valueLevel == .neverDelete || valueLevel == .valuable || suggestedAction == .protect ||
            tags.contains("kept") || tags.contains("protected") || tags.contains("valuable")
    }

    var canTrashIndividually: Bool {
        !blocksTrash && !isPackage && scanIdentity != nil && duplicateGroupID == nil
    }

    var cleanupOpportunity: CleanupOpportunity? {
        let kind: CleanupOpportunity
        if duplicateGroupID != nil {
            guard suggestedAction == .trash else { return nil }
            kind = .extraCopy
        } else if category == .installer && fileExtension.lowercased() != ".app" {
            kind = .installer
        } else if category == .archive {
            kind = .archive
        } else {
            return nil
        }
        // Reuse the conservative local-file and sensitive-path exclusions.
        guard !blocksTrash, sizeClass != .notMeasured, ArchiveCopyPolicy.permits(self) else { return nil }
        return kind
    }

    var isSmallClutter: Bool {
        (sizeClass == .tiny || sizeClass == .small) && cleanupOpportunity != nil
    }

    var isUserLocked: Bool { tags.contains("protected") }
    var isProjectFolder: Bool { isPackage && category == .code && tags.contains("code") }

    var reviewStatus: String {
        if isUserLocked { return "Never Delete" }
        if tags.contains("appStorage") { return "App storage" }
        if tags.contains("kept") { return "Kept by you" }
        if tags.contains("valuable") { return "Marked valuable" }
        if scanIdentity == nil && !isPackage { return "Read-only" }
        if isProjectFolder { return "Project" }
        if tags.contains("skill") { return "Skill or prompt" }
        if valueLevel == .neverDelete || valueLevel == .valuable { return "Auto-protected" }
        if isPackage { return "Read-only" }
        return valueLevel.label
    }

    var reviewAction: String {
        if isProjectFolder { return "Inspect project" }
        if blocksTrash || scanIdentity == nil || isPackage { return "Protected" }
        if duplicateGroupID != nil { return suggestedAction == .trash ? "Check copy" : "Keep copy" }
        if let opportunity = cleanupOpportunity { return opportunity.title }
        return suggestedAction.label
    }

    var reviewGuidance: String {
        if isUserLocked {
            return tags.contains("inheritedLock") ? "A saved Never Delete rule covers this path. The rule belongs to a parent or another spelling of this path." : "You marked this path Never Delete. Renaming and Trash are blocked."
        }
        if tags.contains("appStorage") { return "Tidy Folder keeps its protection settings, history and saved reports here." }
        if tags.contains("kept") || tags.contains("valuable") {
            return "A saved Keep or Valuable decision covers this path. It is excluded from cleanup."
        }
        if scanIdentity == nil, let restriction = reasons.first(where: { $0.hasPrefix("Read-only:") }) { return restriction }
        if isProjectFolder {
            return "Tidy Folder detected a project. Removing the folder could erase unpublished work. Inspect dependencies and builds separately, and verify a clean rebuild before removing any output."
        }
        if tags.contains("skill") { return "Tidy Folder protects possible skills and prompts because they may contain original instructions. Review the source in Finder." }
        if category == .code { return "Tidy Folder protects possible source code and project files. Check for local changes and a verified backup in Finder." }
        if tags.contains("hardlink") { return "This file has multiple names. Removing one may free no space. Inspect its location in Finder." }
        if isPackage || scanIdentity == nil { return "Tidy Folder only moves verified individual files to Trash. Review this item in Finder." }
        if blocksTrash { return "Tidy Folder protects possible original documents. Check the file and its backup in Finder." }
        if let opportunity = cleanupOpportunity { return opportunity.guidance }
        if duplicateGroupID != nil { return "Use duplicate review to compare the paths. One representative stays in place." }
        if category == .screenshot || category == .video || category == .audio || category == .image {
            return "This may be original media. Check whether a project still uses it and verify an archive before removing your local copy."
        }
        return "No clear cleanup signal. Keep this item unless you recognize it and know how to recover it."
    }
}
