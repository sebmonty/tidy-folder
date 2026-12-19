import Darwin
import Foundation

public enum FileCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case screenshot
    case image
    case video
    case audio
    case document
    case archive
    case installer
    case code
    case data
    case download
    case other

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .screenshot: "Screenshots"
        case .image: "Images"
        case .video: "Video"
        case .audio: "Audio"
        case .document: "Documents"
        case .archive: "Archives"
        case .installer: "Installers"
        case .code: "Code"
        case .data: "Data"
        case .download: "Downloads"
        case .other: "Other"
        }
    }
}

public enum SizeClass: String, CaseIterable, Codable, Identifiable, Sendable {
    case notMeasured
    case tiny
    case small
    case medium
    case large
    case huge

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .notMeasured: "Not measured"
        case .tiny: "Tiny"
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .huge: "Huge"
        }
    }
}

public enum ValueLevel: String, CaseIterable, Codable, Identifiable, Sendable {
    case ordinary
    case likelyValuable
    case valuable
    case neverDelete

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .ordinary: "Ordinary"
        case .likelyValuable: "Likely Valuable"
        case .valuable: "Valuable"
        case .neverDelete: "Never Delete"
        }
    }
}

public enum SuggestedAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case keep
    case review
    case rename
    case trash
    case protect

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .keep: "Keep"
        case .review: "Review"
        case .rename: "Rename"
        case .trash: "Trash"
        case .protect: "Protect"
        }
    }
}

public struct ScanIdentity: Codable, Hashable, Sendable {
    public let device: UInt64
    public let inode: UInt64
    public let changeSeconds: Int64
    public let changeNanos: Int64

    public init(_ info: stat) {
        device = UInt64(UInt32(bitPattern: info.st_dev))
        inode = UInt64(info.st_ino)
        changeSeconds = Int64(info.st_ctimespec.tv_sec)
        changeNanos = Int64(info.st_ctimespec.tv_nsec)
    }
}

public struct FileRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String { path }
    public var sizeLabel: String {
        sizeClass == .notMeasured ? sizeClass.label : sizeBytes.tidyHumanSize
    }

    public var path: String
    public var name: String
    public var parentPath: String
    /// Unmeasured items contribute zero to totals; use sizeLabel for display.
    public var sizeBytes: Int64
    /// Only for local, single-link regular files eligible for action-time revalidation.
    public var scanIdentity: ScanIdentity?
    /// Regular-file allocation, not necessarily exclusive space on APFS.
    public var allocatedBytes: Int64?
    public var modifiedAt: Date
    public var lastOpenedAt: Date?
    public var fileExtension: String
    public var category: FileCategory
    public var sizeClass: SizeClass
    public var valueLevel: ValueLevel
    public var suggestedAction: SuggestedAction
    public var reasons: [String]
    public var tags: [String]
    public var contentHash: String?
    public var duplicateGroupID: String?
    public var suggestedName: String?
    public var isPackage: Bool

    public init(
        path: String,
        name: String,
        parentPath: String,
        sizeBytes: Int64,
        modifiedAt: Date,
        lastOpenedAt: Date? = nil,
        fileExtension: String,
        category: FileCategory,
        sizeClass: SizeClass,
        valueLevel: ValueLevel,
        suggestedAction: SuggestedAction,
        reasons: [String],
        tags: [String] = [],
        contentHash: String? = nil,
        duplicateGroupID: String? = nil,
        suggestedName: String? = nil,
        isPackage: Bool = false,
        scanIdentity: ScanIdentity? = nil,
        allocatedBytes: Int64? = nil
    ) {
        self.path = path
        self.name = name
        self.parentPath = parentPath
        self.sizeBytes = sizeBytes
        self.scanIdentity = scanIdentity
        self.allocatedBytes = allocatedBytes
        self.modifiedAt = modifiedAt
        self.lastOpenedAt = lastOpenedAt
        self.fileExtension = fileExtension
        self.category = category
        self.sizeClass = sizeClass
        self.valueLevel = valueLevel
        self.suggestedAction = suggestedAction
        self.reasons = reasons
        self.tags = tags
        self.contentHash = contentHash
        self.duplicateGroupID = duplicateGroupID
        self.suggestedName = suggestedName
        self.isPackage = isPackage
    }
}

public struct DuplicateGroup: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var fileIDs: [String]
    public var sizeBytesPerFile: Int64
    public var reclaimableBytes: Int64

    public init(id: String, fileIDs: [String], sizeBytesPerFile: Int64, reclaimableBytes: Int64 = 0) {
        self.id = id
        self.fileIDs = fileIDs
        self.sizeBytesPerFile = sizeBytesPerFile
        self.reclaimableBytes = max(0, reclaimableBytes)
    }
}

public struct ScanOptions: Codable, Hashable, Sendable {
    public var includeSubfolders: Bool
    public var findDuplicates: Bool
    public var suggestScreenshotNames: Bool
    public var includeHiddenFiles: Bool
    public var maxHashBytes: Int64

    public init(
        includeSubfolders: Bool = false,
        findDuplicates: Bool = true,
        suggestScreenshotNames: Bool = true,
        includeHiddenFiles: Bool = false,
        maxHashBytes: Int64 = .max
    ) {
        self.includeSubfolders = includeSubfolders
        self.findDuplicates = findDuplicates
        self.suggestScreenshotNames = suggestScreenshotNames
        self.includeHiddenFiles = includeHiddenFiles
        self.maxHashBytes = maxHashBytes
    }
}

public struct ScanSummary: Codable, Hashable, Sendable {
    public var totalFiles: Int
    public var totalBytes: Int64
    public var duplicateGroups: Int
    public var duplicateBytes: Int64
    public var largeFiles: Int
    public var smallClutter: Int
    public var screenshotsToRename: Int
    public var valuableFiles: Int
    public var neverDeleteFiles: Int

    public init(
        totalFiles: Int = 0,
        totalBytes: Int64 = 0,
        duplicateGroups: Int = 0,
        duplicateBytes: Int64 = 0,
        largeFiles: Int = 0,
        smallClutter: Int = 0,
        screenshotsToRename: Int = 0,
        valuableFiles: Int = 0,
        neverDeleteFiles: Int = 0
    ) {
        self.totalFiles = totalFiles
        self.totalBytes = totalBytes
        self.duplicateGroups = duplicateGroups
        self.duplicateBytes = duplicateBytes
        self.largeFiles = largeFiles
        self.smallClutter = smallClutter
        self.screenshotsToRename = screenshotsToRename
        self.valuableFiles = valuableFiles
        self.neverDeleteFiles = neverDeleteFiles
    }
}

public struct ScanResult: Codable, Hashable, Sendable {
    public var rootPath: String
    public var scannedAt: Date
    public var records: [FileRecord]
    public var duplicateGroups: [DuplicateGroup]
    public var summary: ScanSummary

    public init(rootPath: String, scannedAt: Date, records: [FileRecord], duplicateGroups: [DuplicateGroup], summary: ScanSummary) {
        self.rootPath = rootPath
        self.scannedAt = scannedAt
        self.records = records
        self.duplicateGroups = duplicateGroups
        self.summary = summary
    }
}

public enum ReviewBucket: String, CaseIterable, Identifiable, Sendable {
    case all
    case cleanup
    case duplicates
    case large
    case small
    case valuable
    case neverDelete
    case automatic
    case screenshots
    case downloads

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: "Review All"
        case .cleanup: "Cleanup Review"
        case .duplicates: "Duplicates"
        case .large: "Large"
        case .small: "Small Clutter"
        case .valuable: "Valuable"
        case .neverDelete: "Never Delete"
        case .automatic: "Auto-protected"
        case .screenshots: "Screenshots"
        case .downloads: "Downloads"
        }
    }
}

public extension Int64 {
    var tidyHumanSize: String {
        FileTypeRules.humanReadableSize(self)
    }
}
