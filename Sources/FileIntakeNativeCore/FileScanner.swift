import Darwin
import CryptoKit
import Foundation

public extension SizeClass {
    static func classify(byteCount: Int64) -> SizeClass {
        switch max(0, byteCount) {
        case 0..<(1 * 1_024 * 1_024):
            return .tiny
        case ..<(10 * 1_024 * 1_024):
            return .small
        case ..<(100 * 1_024 * 1_024):
            return .medium
        case ..<(1_024 * 1_024 * 1_024):
            return .large
        default:
            return .huge
        }
    }
}

public enum FileScanError: Error, LocalizedError {
    case missingPath(URL)
    case unreadablePath(URL)
    case scopeTooLarge(Int)

    public var errorDescription: String? {
        switch self {
        case .missingPath(let url):
            return "Path does not exist: \(url.path)"
        case .unreadablePath(let url):
            return "Path is not readable: \(url.path)"
        case .scopeTooLarge(let limit):
            return "More than \(limit) items. Choose a smaller folder to scan."
        }
    }
}

public final class FileScanner: @unchecked Sendable {
    private let fileManager: FileManager
    private let recordLimit: Int
    private let managedPaths: ManagedPathPolicy
    private let home: URL

    public convenience init(fileManager: FileManager = .default) {
        self.init(recordLimit: 100_000, fileManager: fileManager)
    }

    init(recordLimit: Int, fileManager: FileManager = .default, modelLocations: LocalModelLocations = .init(), home: URL? = nil) {
        self.fileManager = fileManager
        self.recordLimit = recordLimit
        self.managedPaths = ManagedPathPolicy(locations: modelLocations)
        self.home = (home ?? fileManager.homeDirectoryForCurrentUser).standardizedFileURL
    }

    public func scan(
        roots: [URL],
        options: ScanOptions = ScanOptions()
    ) throws -> [FileRecord] {
        let records = try scannedRecords(roots: roots, options: options)

        guard options.findDuplicates else {
            return records
        }

        return DuplicateDetector.annotateDuplicates(in: records).records
    }

    public func scan(
        root: URL,
        options: ScanOptions = ScanOptions()
    ) throws -> [FileRecord] {
        try scannedRecords(roots: [root], options: options)
    }

    private typealias Entry = (record: FileRecord, eligible: Bool)

    private func scannedRecords(
        roots: [URL], options: ScanOptions, cancelled: () -> Bool = { false }
    ) throws -> [FileRecord] {
        var seen = Set<FileRecord.ID>()
        var records: [FileRecord] = []
        var buckets: [Int64: [Int]] = [:]
        for root in roots {
            if cancelled() { throw CancellationError() }
            try inventory(root: root, options: options, cancelled: cancelled) { entry in
                guard seen.insert(entry.record.id).inserted else { return }
                guard records.count < recordLimit else { throw FileScanError.scopeTooLarge(recordLimit) }
                if entry.eligible {
                    buckets[entry.record.sizeBytes, default: []].append(records.count)
                }
                records.append(entry.record)
            }
        }
        for indices in buckets.values where indices.count > 1 {
            for i in indices {
                let record = records[i]
                records[i].contentHash = try Self.checkedHash(
                    for: URL(fileURLWithPath: record.path), size: record.sizeBytes,
                    expected: record.scanIdentity, managedPaths: managedPaths, cancelled: cancelled
                )
            }
        }
        if cancelled() { throw CancellationError() }
        return records
    }

    private func inventory(
        root: URL, options: ScanOptions, cancelled: () -> Bool, visit: (Entry) throws -> Void
    ) throws {
        let root = root.standardizedFileURL
        guard fileManager.fileExists(atPath: root.path) else { throw FileScanError.missingPath(root) }
        let values = try resourceValues(for: root)
        if values.isSymbolicLink == true { return }
        if values.isDirectory != true {
            if !shouldSkip(root, values: values, options: options) {
                try visit(metadata(for: root, values: values, options: options, cancelled: cancelled))
            }
            return
        }
        if Self.isDataless(Self.info(at: root), values: values) { return }
        // A tool may have installed its own package.json directly in the account root.
        let scanningHome = root.path == home.path
        if !scanningHome && shouldRecordDirectory(root, values: values) {
            try visit(metadata(for: root, values: values, options: options, cancelled: cancelled))
            return
        }

        var flags: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !options.includeSubfolders { flags.insert(.skipsSubdirectoryDescendants) }
        if !options.includeHiddenFiles { flags.insert(.skipsHiddenFiles) }
        guard let enumerator = fileManager.enumerator(
            at: root, includingPropertiesForKeys: Array(resourceKeys), options: flags,
            errorHandler: { _, _ in true }
        ) else { throw FileScanError.unreadablePath(root) }

        for case let child as URL in enumerator {
            if cancelled() { throw CancellationError() }
            try autoreleasepool {
                let values = try resourceValues(for: child)
                if shouldSkip(child, values: values, options: options) {
                    if values.isDirectory == true { enumerator.skipDescendants() }
                    return
                }
                if values.isDirectory == true {
                    if scanningHome && enumerator.level == 1 &&
                        ["library", "applications", "node_modules"].contains(child.lastPathComponent.lowercased()) {
                        enumerator.skipDescendants()
                        return
                    }
                    if Self.isDataless(Self.info(at: child), values: values) {
                        enumerator.skipDescendants()
                        return
                    }
                    guard shouldRecordDirectory(child, values: values) else { return }
                    enumerator.skipDescendants()
                }
                try visit(metadata(for: child, values: values, options: options, cancelled: cancelled))
            }
        }
    }

    public func scanResult(
        root: URL,
        options: ScanOptions = ScanOptions()
    ) throws -> ScanResult {
        try scan(root: root, options: options, protectedPaths: [], valuablePaths: [])
    }

    public func scan(
        root: URL,
        options: ScanOptions = ScanOptions(),
        protectedPaths: Set<String>,
        valuablePaths: Set<String>,
        keptPaths: Set<String> = [],
        appStoragePath: String? = nil,
        cancelled: () -> Bool = { false }
    ) throws -> ScanResult {
        var records = try scannedRecords(roots: [root], options: options, cancelled: cancelled)
        let protected = Set(protectedPaths.map(Self.pathKey))
        let valuable = Set(valuablePaths.map(Self.pathKey))
        let kept = Set(keptPaths.map(Self.pathKey))
        let storage = appStoragePath.map { Set([Self.pathKey($0)]) } ?? []
        for i in records.indices {
            if cancelled() { throw CancellationError() }
            if protected.isEmpty && valuable.isEmpty && kept.isEmpty && storage.isEmpty { break }
            let path = Self.pathKey(records[i].path)
            if Self.isProtected(path, by: storage) {
                records[i].valueLevel = .neverDelete
                records[i].suggestedAction = .protect
                records[i].tags.append("appStorage")
            } else if Self.isProtected(path, by: protected) {
                records[i].valueLevel = .neverDelete
                records[i].suggestedAction = .protect
                records[i].tags.append("protected")
                if !protectedPaths.contains(records[i].path) { records[i].tags.append("inheritedLock") }
            } else if records[i].valueLevel != .neverDelete {
                if Self.isProtected(path, by: valuable) {
                    records[i].valueLevel = .valuable
                    records[i].suggestedAction = .keep
                    records[i].reasons.append("marked valuable by user")
                    records[i].tags.append("valuable")
                }
                if Self.isProtected(path, by: kept) {
                    records[i].suggestedAction = .keep
                    records[i].reasons.append("kept by user")
                    records[i].tags.append("kept")
                }
            }
        }
        var groups: [DuplicateGroup] = []
        if options.findDuplicates {
            (records, groups) = DuplicateDetector.annotateDuplicates(in: records)
        }
        if cancelled() { throw CancellationError() }
        return ScanResult(
            rootPath: root.standardizedFileURL.path,
            scannedAt: Date(),
            records: records,
            duplicateGroups: groups,
            summary: summary(for: records, duplicateGroups: groups)
        )
    }

    // Match action-time path comparisons, including common macOS volume aliases.
    static func pathKey(_ path: String) -> String {
        var key = (path as NSString).standardizingPath.precomposedStringWithCanonicalMapping.lowercased()
        let data = "/system/volumes/data"
        if key == data { return "/" }
        if key.hasPrefix(data + "/") { key.removeFirst(data.count) }
        for alias in ["/tmp", "/var", "/etc"] where key == alias || key.hasPrefix(alias + "/") {
            return "/private" + key
        }
        return key
    }

    private static func isProtected(_ path: String, by paths: Set<String>) -> Bool {
        guard !paths.isEmpty else { return false }
        var current = path
        while !current.isEmpty {
            if paths.contains(current) { return true }
            if current == "/" { break }
            current = (current as NSString).deletingLastPathComponent
        }
        return false
    }

    public func duplicateGroups(
        in records: [FileRecord],
        minimumCount: Int = 2
    ) -> [DuplicateGroup] {
        DuplicateDetector.groups(from: records, minimumCount: minimumCount)
    }

    public func record(
        for url: URL,
        options: ScanOptions = ScanOptions()
    ) throws -> FileRecord {
        let url = url.standardizedFileURL
        let values = try resourceValues(for: url)
        var entry = try metadata(for: url, values: values, options: options)
        if entry.eligible {
            entry.record.contentHash = try Self.checkedHash(
                for: url, size: entry.record.sizeBytes, expected: entry.record.scanIdentity, managedPaths: managedPaths
            )
        }
        return entry.record
    }

    private static func info(at url: URL) -> stat? {
        var info = stat()
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path, lstat(path, &info) == 0 else { return nil }
            return info
        }
    }

    private static func isDataless(_ info: stat?, values: URLResourceValues) -> Bool {
        (info?.st_flags ?? 0) & UInt32(SF_DATALESS) != 0 ||
            values.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    static func hashableFile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 &&
            info.st_flags & UInt32(SF_DATALESS) == 0 && info.st_size >= 0
    }

    private func metadata(
        for url: URL, values: URLResourceValues, options: ScanOptions, cancelled: () -> Bool = { false }
    ) throws -> Entry {
        let isDirectory = values.isDirectory ?? false
        let isRegularFile = values.isRegularFile ?? false
        let isPackage = values.isPackage ?? false
        let name = url.lastPathComponent
        let ext = FileTypeRules.normalizedExtension(for: url)
        let info = Self.info(at: url)
        let dataless = Self.isDataless(info, values: values) || ext == ".icloud"
        let restriction: ManagedPathPolicy.Kind?
        if dataless {
            restriction = .dataless
        } else if values.ubiquitousItemDownloadingStatus != nil {
            restriction = .synced
        } else {
            restriction = managedPaths.restriction(at: url, isDirectory: isDirectory)
        }
        let regular = info.flatMap { $0.st_mode & S_IFMT == S_IFREG ? $0 : nil }
        let measuredBytes: Int64?
        if isDirectory {
            measuredBytes = dataless || isProtectedDirectory(url) ? nil : try directorySize(at: url, cancelled: cancelled)
        } else {
            measuredBytes = regular?.st_size ?? values.fileSize.map { Int64($0) }
        }
        let sizeBytes = measuredBytes ?? 0
        let screenshot = ScreenshotDetector.detect(fileName: name)
        let classification = FileClassifier.classify(
            url: url,
            isDirectory: isDirectory,
            sizeBytes: sizeBytes,
            screenshot: screenshot,
            options: options,
            fileManager: fileManager
        )
        let suggestedName = options.suggestScreenshotNames || classification.suggestedAction == .rename
            ? RenameSuggester.suggestedName(
                fileName: name,
                category: classification.category,
                modifiedAt: values.contentModificationDate,
                screenshot: screenshot,
                tags: classification.tags
            )
            : nil

        let safeFile = restriction == nil && isRegularFile && !isPackage && values.isSymbolicLink == false
            && regular.map(Self.hashableFile) == true
        var record = FileRecord(
            path: url.standardizedFileURL.path,
            name: name,
            parentPath: url.standardizedFileURL.deletingLastPathComponent().path,
            sizeBytes: sizeBytes,
            modifiedAt: values.contentModificationDate ?? Date.distantPast,
            lastOpenedAt: values.contentAccessDate,
            fileExtension: ext,
            category: classification.category,
            sizeClass: measuredBytes == nil ? .notMeasured : SizeClass.classify(byteCount: sizeBytes),
            valueLevel: classification.valueLevel,
            suggestedAction: classification.suggestedAction,
            reasons: classification.reasons,
            tags: classification.tags,
            contentHash: nil,
            duplicateGroupID: nil,
            suggestedName: suggestedName == name ? nil : suggestedName,
            isPackage: isPackage || isDirectory,
            scanIdentity: safeFile ? regular.map(ScanIdentity.init) : nil,
            allocatedBytes: regular.map { Int64($0.st_blocks) * 512 }
        )
        if let regular, regular.st_nlink > 1 { record.tags.append("hardlink") }
        if let restriction {
            record.valueLevel = .neverDelete
            record.suggestedAction = .protect
            record.suggestedName = nil
            record.tags.append(restriction.rawValue)
            record.reasons.insert(restriction.reason, at: 0)
        }
        return (record, options.findDuplicates && safeFile && sizeBytes <= options.maxHashBytes)
    }

    private var resourceKeys: Set<URLResourceKey> {
        [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .isHiddenKey,
            .isPackageKey,
            .fileSizeKey,
            .ubiquitousItemDownloadingStatusKey,
            .contentModificationDateKey,
            .contentAccessDateKey
        ]
    }

    private func resourceValues(for url: URL) throws -> URLResourceValues {
        try url.resourceValues(forKeys: resourceKeys)
    }

    private func shouldSkip(
        _ url: URL,
        values: URLResourceValues,
        options: ScanOptions
    ) -> Bool {
        if values.isHidden == true, !options.includeHiddenFiles {
            return true
        }
        if values.isSymbolicLink == true {
            return true
        }
        return FileTypeRules.skippedExtensions.contains(FileTypeRules.normalizedExtension(for: url))
    }

    private func shouldRecordDirectory(_ url: URL, values: URLResourceValues) -> Bool {
        values.isPackage == true || isProtectedDirectory(url)
    }

    private func isProtectedDirectory(_ url: URL) -> Bool {
        FileClassifier.looksLikeSkillDirectory(url, fileManager: fileManager)
            || FileClassifier.looksLikeCodebase(url: url, isDirectory: true, fileManager: fileManager)
    }

    private func directorySize(at root: URL, cancelled: () -> Bool) throws -> Int64? {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else {
            return nil
        }

        var total: Int64 = 0
        for case let child as URL in enumerator {
            if cancelled() { throw CancellationError() }
            guard let info = Self.info(at: child) else { continue }
            if info.st_mode & S_IFMT == S_IFDIR,
               info.st_flags & UInt32(SF_DATALESS) != 0 || isProtectedDirectory(child) {
                enumerator.skipDescendants()
            } else if info.st_mode & S_IFMT == S_IFREG {
                total += info.st_size
            }
        }
        return total
    }

    // Never follow a replaced leaf or wait for a FIFO writer. Validate the same
    // descriptor we read, not the path that was inspected during enumeration.
    static func checkedHash(
        for url: URL, size: Int64, expected: ScanIdentity? = nil,
        managedPaths: ManagedPathPolicy = .init(), cancelled: () -> Bool = { false }
    ) throws -> String? {
        if cancelled() { throw CancellationError() }
        guard url.pathExtension.lowercased() != "icloud",
              managedPaths.restriction(at: url, isDirectory: false) == nil,
              let before = Self.info(at: url), hashableFile(before), before.st_size == size,
              expected == nil || ScanIdentity(before) == expected else { return nil }
        let fd = url.withUnsafeFileSystemRepresentation { open($0!, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else {
            if errno == ELOOP || errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard hashableFile(info), info.st_size == size,
              ScanIdentity(info) == ScanIdentity(before) else { return nil }

        var remaining = size
        var hasher = SHA256()
        while remaining > 0 {
            if cancelled() { throw CancellationError() }
            let count = Int(min(remaining, 1_024 * 1_024))
            guard let data = try autoreleasepool(invoking: { try handle.read(upToCount: count) }),
                  !data.isEmpty else { return nil }
            remaining -= Int64(data.count)
            hasher.update(data: data)
        }

        var after = stat()
        guard fstat(fd, &after) == 0, hashableFile(after), after.st_size == size,
              ScanIdentity(after) == ScanIdentity(info),
              let current = Self.info(at: url), ScanIdentity(current) == ScanIdentity(info),
              info.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              info.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func summary(
        for records: [FileRecord],
        duplicateGroups: [DuplicateGroup]
    ) -> ScanSummary {
        ScanSummary(
            totalFiles: records.count,
            totalBytes: records.reduce(Int64(0)) { $0 + $1.sizeBytes },
            duplicateGroups: duplicateGroups.count,
            duplicateBytes: duplicateGroups.reduce(Int64(0)) { $0 + $1.reclaimableBytes },
            largeFiles: records.filter { $0.sizeClass == .large || $0.sizeClass == .huge }.count,
            smallClutter: records.filter(\.isSmallClutter).count,
            screenshotsToRename: records.filter { $0.category == .screenshot && $0.suggestedName != nil }.count,
            valuableFiles: records.filter { $0.valueLevel == .valuable }.count,
            neverDeleteFiles: records.filter(\.isUserLocked).count
        )
    }
}
