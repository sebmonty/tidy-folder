import Darwin
import Foundation

public struct DriveSearchProgress: Sendable {
    public fileprivate(set) var paths: [URL] = []
    public fileprivate(set) var visited = 0
    public fileprivate(set) var matches = 0
    public fileprivate(set) var skipped = 0
    public fileprivate(set) var boundaries = 0
}

public enum DriveSearch {
    public static let resultLimit = 500
    private static let dataRoot = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)

    public static func orderedRoots(_ volumes: [URL]) -> [URL] {
        guard volumes.contains(where: { $0.path == "/" }) else { return volumes }
        return [dataRoot] + volumes.filter { $0.path != dataRoot.path }
    }

    static func finderPath(_ original: URL, backing: URL = dataRoot,
                           visible: URL = URL(fileURLWithPath: "/", isDirectory: true)) -> URL {
        let prefix = backing.path + "/"
        let path = original.path
        guard path.hasPrefix(prefix) else { return original }
        let candidate = visible.appendingPathComponent(String(path.dropFirst(prefix.count)), isDirectory: false)
        var source = stat()
        var alternate = stat()
        guard lstat(path, &source) == 0, lstat(candidate.path, &alternate) == 0,
              source.st_dev == alternate.st_dev, source.st_ino == alternate.st_ino else { return original }
        return candidate
    }

    /// Roots are explicitly selected volumes. Cancellation is cooperative between filesystem calls.
    public static func walk(roots: [URL], query: String,
                            cancelled: () -> Bool, report: (DriveSearchProgress) -> Void) {
        var state = DriveSearchProgress()
        guard !query.isEmpty else { report(state); return }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        let clock = ContinuousClock()
        var next = clock.now
        var scope = DirectoryWalkScope()
        // A selected root isn't itself a result until its name is seen in a parent.
        var unlistedRoots: [DirectoryWalkScope.VolumeID: Set<ino_t>] = [:]
        func match(_ path: URL?) {
            guard let path else { return }
            state.matches += 1
            if state.paths.count < resultLimit { state.paths.append(finderPath(path)) }
        }
        func visit(_ fd: Int32, _ path: URL, within parent: DirectoryWalkScope.VolumeID?,
                   depth: Int, matching row: URL?) {
            guard let dir = fdopendir(fd) else { close(fd); state.skipped += 1; match(row); return }
            defer { closedir(dir) }
            let volume: DirectoryWalkScope.VolumeID
            switch scope.enter(fd, within: parent) {
            case .entered(let id):
                volume = id
                if parent == nil {
                    var info = stat()
                    if fstat(fd, &info) == 0 { unlistedRoots[id, default: []].insert(info.st_ino) }
                }
                match(row)
            case .alreadyVisited:
                if let row, let parent, unlistedRoots[parent]?.isEmpty == false {
                    var info = stat()
                    if fstat(fd, &info) == 0, unlistedRoots[parent]?.remove(info.st_ino) != nil { match(row) }
                }
                return
            case .otherVolume: state.boundaries += 1; return
            case .unavailable: state.skipped += 1; match(row); return
            }
            while !cancelled() {
                if clock.now >= next {
                    report(state)
                    next = clock.now.advanced(by: .milliseconds(200))
                }
                errno = 0
                guard let entry = readdir(dir) else {
                    if errno != 0 { state.skipped += 1 }
                    return
                }
                withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                    tuple.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { raw in
                        guard let name = String(validatingCString: raw) else { state.skipped += 1; return }
                        guard name != ".", name != ".." else { return }
                        state.visited += 1
                        let row = name.localizedCaseInsensitiveContains(query)
                            ? path.appendingPathComponent(name, isDirectory: false) : nil
                        let kind = Int32(entry.pointee.d_type)
                        if kind == DT_UNKNOWN {
                            var info = stat()
                            guard fstatat(fd, raw, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                                state.skipped += 1; match(row); return
                            }
                            guard info.st_mode & S_IFMT == S_IFDIR else { match(row); return }
                        } else if kind != DT_DIR { match(row); return }
                        guard depth < 128 else { state.skipped += 1; match(row); return }
                        let child = openat(fd, raw, flags)
                        guard child >= 0 else { state.skipped += 1; match(row); return }
                        visit(child, path.appendingPathComponent(name, isDirectory: true),
                              within: volume, depth: depth + 1, matching: row)
                    }
                }
            }
        }
        for root in roots {
            if cancelled() { break }
            let fd = open(root.path, flags)
            guard fd >= 0 else { state.skipped += 1; continue }
            visit(fd, root, within: nil, depth: 0, matching: nil)
        }
        report(state)
    }
}
