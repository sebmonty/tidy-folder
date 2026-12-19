import Darwin
import Foundation

public struct RenderFrames: Sendable, Codable {
    public fileprivate(set) var count = 0
    public fileprivate(set) var bytes: Int64 = 0
    public fileprivate(set) var hardLinkedBytes: Int64 = 0

    static let directories: Set<String> = ["review", "frames", "renders", "render"]

    static func numberedPNG(_ raw: UnsafePointer<CChar>, length: Int) -> Bool {
        guard length >= 8, strcasecmp(raw + length - 4, ".png") == 0 else { return false }
        return (length - 8 ..< length - 4).allSatisfy { (48...57).contains(raw[$0]) }
    }

    fileprivate mutating func merge(_ other: Self) {
        count += other.count
        bytes += other.bytes
        hardLinkedBytes += other.hardLinkedBytes
    }
}

public struct FolderFootprint: Sendable, Codable {
    public let url: URL
    public let bytes: Int64
    public let files: Int
    public let skipped: Int
    /// Newest observed regular-file timestamps, never the directory's own timestamps.
    public let latestModified: Date?
    /// Filesystem atime is a weak signal, not the last time a person opened the folder.
    public let latestAccessed: Date?
    public let olderBytes: Int64
    public let downloadPackageBytes: Int64
    public let advice: FolderAdvice?
    public internal(set) var rebuildReviewBytes: Int64 = 0
    public internal(set) var hasProjectMarker = false
    public internal(set) var frames = RenderFrames()

    public var reviewHint: String {
        if frames.count > 0 { return "\(frames.bytes.tidyHumanSize) in numbered PNGs · possible render frames" }
        if let advice { return advice.category }
        if rebuildReviewBytes > 0 { return "Inspect \(rebuildReviewBytes.tidyHumanSize) in dependencies or builds" }
        if hasProjectMarker { return "Review project and check for local-only work" }
        if skipped > 0 { return "Incomplete coverage" }
        return olderBytes > 0 ? "Inspect older files" : "No older allocation observed"
    }
}

public struct DriveFolderProgress: Sendable, Codable {
    public fileprivate(set) var files = 0
    public fileprivate(set) var folders = 0
    public fileprivate(set) var bytes: Int64 = 0
    public fileprivate(set) var logicalBytes: Int64 = 0
    public fileprivate(set) var skipped = 0
    public fileprivate(set) var currentPath = ""
}

public struct DriveFolderReport: Sendable, Codable {
    public let largest: [FolderFootprint]
    public let review: [FolderFootprint]
    public let children: [FolderFootprint]
    /// Largest counted regular files across the scope, not recommendations.
    public let largestFiles: [ScanInventoryEntry]
    public let progress: DriveFolderProgress
    public let cancelled: Bool
    public let skippedReasons: [String: Int]
    /// First resultLimit errors for local drill-down. Reason counts are not capped.
    public let skippedEntries: [ScanInventoryEntry]
    /// Union of qualifying observed subtrees, not an estimate of reclaimable space.
    public let reviewCoveredBytes: Int64
    public let reviewFolderCount: Int
    public internal(set) var childrenByAge: [FolderFootprint] = []
    public internal(set) var olderFiles: [ScanInventoryEntry] = []
    public internal(set) var frames = RenderFrames()
    public internal(set) var renderFolders: [FolderFootprint] = []

    // Keep the deepest visible row for near-single-child chains. Raw results
    // remain available: the parent can still contain other files or skips.
    public var focusedLargest: [FolderFootprint] {
        var biggestChild: [String: Int64] = [:]
        for row in largest {
            let parent = row.url.deletingLastPathComponent().path
            biggestChild[parent] = max(biggestChild[parent] ?? 0, row.bytes)
        }
        return largest.filter { row in
            guard row.bytes > 0, row.advice == nil, !row.hasProjectMarker,
                  let child = biggestChild[row.url.path] else { return true }
            return row.bytes - child > row.bytes / 100
        }
    }
}

public enum DriveFolderScan {
    public static let resultLimit = 200
    public static let fileResultLimit = 50
    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
        init(_ s: stat) { device = s.st_dev; inode = s.st_ino }
    }

    private struct Totals {
        var bytes: Int64 = 0, older: Int64 = 0, packages: Int64 = 0, covered: Int64 = 0
        var modified: Date?, accessed: Date?
        var files = 0, skipped = 0
        var blocksAdvice = false
        var rebuild: Int64 = 0
        var project = false
        var frames = RenderFrames()

        mutating func dates(_ m: Date?, _ a: Date?) {
            if let m, modified.map({ m > $0 }) ?? true { modified = m }
            if let a, accessed.map({ a > $0 }) ?? true { accessed = a }
        }

        mutating func merge(_ child: Self) {
            bytes += child.bytes; older += child.older; packages += child.packages
            covered += child.covered; files += child.files; skipped += child.skipped
            rebuild += child.rebuild
            frames.merge(child.frames)
            blocksAdvice = blocksAdvice || child.blocksAdvice
            dates(child.modified, child.accessed)
        }
    }

    private struct Row {
        let url: URL
        let totals: Totals
        let rule: AdviceRule?
        let parent: ManifestSignals?

        func footprint(_ url: URL) -> FolderFootprint {
            FolderFootprint(url: url, bytes: totals.bytes, files: totals.files, skipped: totals.skipped,
                            latestModified: totals.modified, latestAccessed: totals.accessed,
                            olderBytes: totals.older, downloadPackageBytes: totals.packages,
                            advice: rule?.advice(older: totals.older, packages: totals.packages, parent: parent),
                            rebuildReviewBytes: totals.rebuild, hasProjectMarker: totals.project, frames: totals.frames)
        }
    }

    private struct Ranking {
        var rows: [Row] = []
        var metric: KeyPath<Totals, Int64> = \.bytes
        mutating func add(_ row: Row) {
            func precedes(_ other: Row) -> Bool {
                let a = row.totals[keyPath: metric], b = other.totals[keyPath: metric]
                if a != b { return a > b }
                return row.totals.bytes != other.totals.bytes ? row.totals.bytes > other.totals.bytes : row.url.path < other.url.path
            }
            if rows.count == resultLimit, let last = rows.last, !precedes(last) { return }
            var lo = 0, hi = rows.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if precedes(rows[mid]) { hi = mid } else { lo = mid + 1 }
            }
            rows.insert(row, at: lo)
            if rows.count > resultLimit { rows.removeLast() }
        }
        func presented() -> [FolderFootprint] {
            var seen = Set<String>()
            return rows.compactMap { row in
                let url = DriveSearch.finderPath(row.url)
                return seen.insert(url.path).inserted ? row.footprint(url) : nil
            }
        }
    }

    private struct Exclusions {
        var paths = Set<String>()
        var byParent: [String: [String]] = [:]
        init(_ input: Set<String>) {
            for value in input {
                let path = FolderReviewHint.reviewPath(URL(fileURLWithPath: value, isDirectory: false))
                paths.insert(path)
                if let slash = path.lastIndex(of: "/") {
                    let parent = String(path[..<slash])
                    byParent[parent.isEmpty ? "/" : parent, default: []].append(String(path[path.index(after: slash)...]))
                }
            }
        }
        func excludesRoot(_ root: URL) -> Bool {
            guard !paths.isEmpty else { return false }
            let path = FolderReviewHint.reviewPath(root)
            return paths.contains { $0 == "/" || path == $0 || path.hasPrefix($0 + "/") }
        }
        static func matches(_ raw: UnsafePointer<CChar>, count: Int, names: [String]) -> Bool {
            // Only consulted in the staging/destination parent(s). Compare ordinary names in place.
            if names.contains(where: { strcasecmp(raw, $0) == 0 }) { return true }
            guard UnsafeRawBufferPointer(start: raw, count: count).contains(where: { $0 >= 128 }),
                  let name = String(validatingCString: raw) else { return false }
            return names.contains(name.precomposedStringWithCanonicalMapping.lowercased())
        }
    }

    private struct FileRanking {
        var rows: [ScanInventoryEntry] = []

        mutating func add(_ bytes: Int64, raw: UnsafePointer<CChar>, prefix: String, nameLength: Int, modified: Date, accessed: Date) {
            if rows.count == fileResultLimit, let last = rows.last, let floor = last.allocatedBytes {
                if bytes < floor { return }
                // Compare a tied dirent directly to the cutoff path; don't construct a losing URL or filename.
                if bytes == floor {
                    let n = prefix.utf8.count
                    let comparison = last.path.withCString { cutoff in
                        let directoryOrder = strncmp(prefix, cutoff, n)
                        return directoryOrder == 0 ? strcmp(raw, cutoff + n) : directoryOrder
                    }
                    if comparison >= 0 { return }
                }
            }
            let name = String(decoding: UnsafeRawBufferPointer(start: raw, count: nameLength), as: UTF8.self)
            let entry = ScanInventoryEntry(kind: "file", path: prefix + name, allocatedBytes: bytes,
                                           modified: modified, accessed: accessed, note: nil)
            var lo = 0, hi = rows.count
            while lo < hi {
                let mid = (lo + hi) / 2, other = rows[mid]
                if bytes > (other.allocatedBytes ?? 0) || (bytes == other.allocatedBytes && entry.path.utf8.lexicographicallyPrecedes(other.path.utf8)) {
                    hi = mid
                } else { lo = mid + 1 }
            }
            rows.insert(entry, at: lo)
            if rows.count > fileResultLimit { rows.removeLast() }
        }
    }

    private static func date(_ ts: timespec) -> Date {
        Date(timeIntervalSince1970: Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9)
    }

    private static func packageName(_ name: UnsafePointer<CChar>) -> Bool {
        guard let dot = strrchr(name, 46), dot != name else { return false }
        let ext = dot + 1
        return packageExtensions.contains(where: { strcasecmp(ext, $0) == 0 })
    }

    private static let packageExtensions = FileTypeRules.archiveExtensions.union(FileTypeRules.installerExtensions)
        .subtracting([".app"]).union([".xip", ".mpkg", ".iso"]).map { String($0.dropFirst()) }

    private static let sensitiveExtensions: [String] = ["kdbx", "kdb", "keychain-db", "keychain", "p12", "pfx", "backup", "sparseimage"]
    private static let documentExtensions: [String] = ["pdf", "doc", "docx", "txt", "csv", "xlsx"]
    private static let importantNames: [String] = ["invoice", "receipt", "statement", "contract", "board meeting", "tax return"]

    private static func sensitiveFile(_ raw: UnsafePointer<CChar>, oldDownload: Bool) -> Bool {
        if oldDownload && (strcasestr(raw, "backup") != nil || strcasestr(raw, "time machine") != nil) { return true }
        if strcasecmp(raw, "wallet.dat") == 0 || strcmp(raw, "id_rsa") == 0 || strcmp(raw, "id_ed25519") == 0 { return true }
        guard let dot = strrchr(raw, 46) else { return false }
        if sensitiveExtensions.contains(where: { strcasecmp(dot + 1, $0) == 0 }) { return true }
        return (oldDownload || documentExtensions.contains(where: { strcasecmp(dot + 1, $0) == 0 }))
            && importantNames.contains(where: { strcasestr(raw, $0) != nil })
    }

    private static func reason(_ code: Int32) -> String {
        switch code {
        case EACCES, EPERM: "Permission denied"
        case ENOENT, ENOTDIR: "Disappeared"
        case EMFILE, ENFILE: "Descriptor limit"
        default: "Read error"
        }
    }

    /// Post-order folder events aggregate observed regular files (including the selected root).
    /// File events carry their own allocation; totals charge a hard link only at its first path.
    /// Symlinks and special files are not followed or inventoried. Mount boundaries, excluded
    /// subtrees and already visited directories are out of scope, not read errors.
    public static func run(roots: [URL], protectedPaths: Set<String> = [], excludedPaths: Set<String> = [],
                           inventory: ((ScanInventoryEntry) -> Void)? = nil, cancelled: () -> Bool,
                           progress: (DriveFolderProgress) -> Void) -> DriveFolderReport {
        measure(roots: roots, protectedPaths: protectedPaths, excludedPaths: excludedPaths, inventory: inventory,
                cancelled: cancelled, progress: progress, asOf: Date(), locationRoot: FolderReviewHint.reviewPath)
    }

    // The testable clock and logical volume root let fixtures exercise real traversal without touching a home directory.
    static func measure(roots: [URL], protectedPaths: Set<String> = [], excludedPaths: Set<String> = [],
                        inventory: ((ScanInventoryEntry) -> Void)? = nil, cancelled: () -> Bool,
                        progress: (DriveFolderProgress) -> Void, asOf: Date, locationRoot: (URL) -> String) -> DriveFolderReport {
        let policy = FolderReviewPolicy(protectedPaths: protectedPaths), exclusions = Exclusions(excludedPaths)
        let cutoff = asOf.addingTimeInterval(-180 * 86400)
        var state = DriveFolderProgress(), stopped = false
        var largest = Ranking(), review = Ranking(), children = Ranking(), files = FileRanking()
        var childrenByAge = Ranking(metric: \.older), olderFiles = FileRanking()
        var renders = Ranking(metric: \.frames.bytes), frames = RenderFrames()
        var reasons: [String: Int] = [:], examples: [ScanInventoryEntry] = []
        var covered: Int64 = 0, findings = 0
        var links = Set<Identity>(), scope = DirectoryWalkScope()
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let clock = ContinuousClock()
        var next = clock.now

        func skip(_ reason: String, _ path: @autoclosure () -> String) {
            state.skipped += 1
            reasons[reason, default: 0] += 1
            guard examples.count < resultLimit || inventory != nil else { return }
            let event = ScanInventoryEntry(kind: "skipped", path: path(), allocatedBytes: nil,
                                           modified: nil, accessed: nil, note: reason)
            if examples.count < resultLimit { examples.append(event) }
            inventory?(event)
        }
        func stop() -> Bool {
            if !stopped { stopped = cancelled() }
            return stopped
        }
        func finish(_ url: URL, _ path: String, _ location: FolderLocation, _ totals: inout Totals,
                    local: ManifestSignals, parent: ManifestSignals?, depth: Int, opened: Bool, renderGroup: Bool = false) {
            let partial = stopped || totals.skipped > 0
            inventory?(.init(kind: "folder", path: url.path, allocatedBytes: opened ? totals.bytes : nil,
                             modified: totals.modified, accessed: totals.accessed,
                             note: partial ? (stopped ? "Cancelled; partial subtree" : "Incomplete subtree") : nil))
            guard !stopped else { return }
            var rule: AdviceRule?
            totals.project = local.packageJSON || local.swiftPackage || local.pythonSpec || totals.project
            if let candidate = location.rule, !partial, !totals.blocksAdvice, policy.permits(path),
               candidate.qualifies(bytes: totals.bytes, older: totals.older, packages: totals.packages, local: local) {
                rule = candidate
                totals.covered = totals.bytes
                switch candidate {
                case .node, .python, .swiftBuild, .nextBuild, .xcode, .gradleCaches:
                    totals.rebuild = totals.bytes
                default: break
                }
                findings += 1
            }
            let row = Row(url: url, totals: totals, rule: rule, parent: rule == nil ? nil : parent)
            if depth > 0 { largest.add(row) }
            if depth == 1 {
                children.add(row)
                childrenByAge.add(row)
            }
            if rule != nil { review.add(row) }
            if renderGroup && totals.frames.count > 0 { renders.add(row) }
        }
        func visit(_ fd: Int32, _ url: URL, _ path: String, _ location: FolderLocation, _ device: dev_t, _ volume: DirectoryWalkScope.VolumeID,
                   _ depth: Int, _ parent: ManifestSignals?, withinCandidate: Bool, renderGroup: Bool = false) -> Totals {
            let local = ManifestSignals()
            let checkFrames = location.inRenderTree && !location.sensitive && policy.permits(path)
            let checkSensitive = withinCandidate || location.rule != nil
            var totals = Totals(blocksAdvice: location.sensitive)
            let before = state.skipped
            guard let dir = fdopendir(fd) else {
                let error = errno
                close(fd); skip(reason(error), url.path); totals.skipped = 1
                finish(url, path, location, &totals, local: local, parent: parent, depth: depth, opened: false)
                return totals
            }
            defer { closedir(dir) }
            let excludedNames = exclusions.byParent.isEmpty ? nil : exclusions.byParent[FolderReviewHint.reviewPath(url)]
            let directory = url.path
            let filePrefix = directory.hasSuffix("/") ? directory : directory + "/"
            state.folders += 1
            while !stop() {
                if clock.now >= next {
                    state.currentPath = url.path
                    progress(state)
                    next = clock.now.advanced(by: .milliseconds(200))
                    if stop() { break }
                }
                errno = 0
                guard let entry = readdir(dir) else {
                    if errno != 0 { skip(reason(errno), url.path) }
                    break
                }
                withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                    tuple.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { raw in
                        if raw[0] == 46 && (raw[1] == 0 || (raw[1] == 46 && raw[2] == 0)) { return }
                        if let excludedNames, Exclusions.matches(raw, count: Int(entry.pointee.d_namlen), names: excludedNames) { return }
                        func filePath() -> String {
                            url.appendingPathComponent(String(decodingCString: UnsafeRawPointer(raw).assumingMemoryBound(to: UInt8.self), as: UTF8.self),
                                                       isDirectory: false).path
                        }
                        var s = stat()
                        guard fstatat(fd, raw, &s, AT_SYMLINK_NOFOLLOW) == 0 else { skip(reason(errno), filePath()); return }
                        guard s.st_dev == device else { totals.blocksAdvice = true; return }
                        switch s.st_mode & S_IFMT {
                        case S_IFREG:
                            let m = date(s.st_mtimespec), a = date(s.st_atimespec)
                            let allocated = Int64(s.st_blocks) * 512
                            let counted = s.st_nlink <= 1 || links.insert(Identity(s)).inserted
                            let charged = counted ? allocated : 0
                            totals.files += 1; state.files += 1
                            totals.bytes += charged; state.bytes += charged
                            totals.dates(m, a)
                            if counted {
                                state.logicalBytes += s.st_size
                                if checkFrames && RenderFrames.numberedPNG(raw, length: Int(entry.pointee.d_namlen)) {
                                    totals.frames.count += 1
                                    totals.frames.bytes += charged
                                    if s.st_nlink > 1 { totals.frames.hardLinkedBytes += charged }
                                }
                                files.add(allocated, raw: raw, prefix: filePrefix, nameLength: Int(entry.pointee.d_namlen),
                                          modified: m, accessed: a)
                            }
                            let oldDownload = location.inDownloads && m <= cutoff && packageName(raw)
                            if m <= cutoff {
                                totals.older += charged
                                if charged > 0 {
                                    olderFiles.add(charged, raw: raw, prefix: filePrefix, nameLength: Int(entry.pointee.d_namlen),
                                                   modified: m, accessed: a)
                                }
                                if oldDownload { totals.packages += charged }
                            }
                            if checkSensitive && !totals.blocksAdvice && sensitiveFile(raw, oldDownload: oldDownload) {
                                totals.blocksAdvice = true
                            }
                            local.observe(raw)
                            inventory?(.init(kind: "file", path: filePath(), allocatedBytes: allocated,
                                             modified: m, accessed: a, note: counted ? nil : "Hard link; allocation counted at another path"))
                        case S_IFDIR:
                            guard let name = String(validatingCString: raw) else { skip("Invalid name", filePath()); return }
                            let child = url.appendingPathComponent(name, isDirectory: true)
                            let component = name.precomposedStringWithCanonicalMapping.lowercased()
                            if component == ".git" { totals.project = true }
                            let childPath = (path == "/" ? "" : path) + "/" + component
                            let childLocation = location.child(component)
                            let handle = depth < 128 ? openat(fd, raw, flags) : -1
                            var actual = stat(), failure: String?
                            if handle < 0 { failure = depth >= 128 ? "Depth" : reason(errno) }
                            else if fstat(handle, &actual) != 0 { failure = reason(errno) }
                            else if Identity(actual) != Identity(s) { failure = "Entry changed" }
                            else {
                                switch scope.enter(handle, within: volume) {
                                case .entered(let childVolume):
                                    // Group by outer render tree; inside one, split by direct child (often a version).
                                    let group = childLocation.inRenderTree && (!location.inRenderTree || depth == 0)
                                    totals.merge(visit(handle, child, childPath, childLocation, device, childVolume, depth + 1, local,
                                                       withinCandidate: checkSensitive, renderGroup: group))
                                    return
                                case .otherVolume, .alreadyVisited:
                                    totals.blocksAdvice = true
                                    close(handle); return
                                case .unavailable: failure = reason(errno)
                                }
                            }
                            if handle >= 0 { close(handle) }
                            skip(failure ?? "Read error", child.path)
                            var missing = Totals(skipped: 1)
                            finish(child, childPath, childLocation, &missing, local: local,
                                   parent: nil, depth: depth + 1, opened: false)
                        default: break
                        }
                    }
                }
            }
            totals.skipped = state.skipped - before
            finish(url, path, location, &totals, local: local, parent: parent, depth: depth, opened: true, renderGroup: renderGroup)
            return totals
        }
        for root in roots {
            if stop() { break }
            if exclusions.excludesRoot(root) { continue }
            state.currentPath = root.path
            let fd = open(root.path, flags)
            guard fd >= 0 else { skip(reason(errno), root.path); continue }
            var s = stat()
            guard fstat(fd, &s) == 0 else { let error = errno; close(fd); skip(reason(error), root.path); continue }
            switch scope.enter(fd) {
            case .entered(let volume):
                let path = locationRoot(root)
                let totals = visit(fd, root, path, FolderLocation(path), s.st_dev, volume, 0, nil, withinCandidate: false)
                covered += totals.covered
                frames.merge(totals.frames)
            case .alreadyVisited, .otherVolume: close(fd)
            case .unavailable: let error = errno; close(fd); skip(reason(error), root.path)
            }
        }
        progress(state)
        return DriveFolderReport(largest: largest.presented(), review: review.presented(), children: children.presented(),
                                 largestFiles: files.rows, progress: state, cancelled: stopped, skippedReasons: reasons, skippedEntries: examples,
                                 reviewCoveredBytes: covered, reviewFolderCount: findings,
                                 childrenByAge: childrenByAge.presented(), olderFiles: olderFiles.rows,
                                 frames: frames, renderFolders: renders.presented())
    }
}
