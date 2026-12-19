import Darwin
import Foundation

/// A local filesystem preview, not Finder's complete Trash inventory or a promise of
/// reclaimable space. Provider/iCloud and remote Trash may have additional items.
public struct TrashPreview: Sendable {
    public enum Issue: Hashable, Sendable {
        case permissionDenied, disconnected, unavailable
    }

    public private(set) var files = 0       // Regular entries, including each hard-link name.
    public private(set) var folders = 0     // Distinct opened directories, excluding Trash roots.
    public private(set) var otherItems = 0  // Symlinks and special entries; never opened.
    public private(set) var allocatedBytes: Int64 = 0 // Regular-file blocks, once per inode.
    public private(set) var issues: [Issue: Int] = [:]
    public private(set) var cancelled = false
    public var skipped: Int { issues.values.reduce(0, +) }
    public var isComplete: Bool { !cancelled && issues.isEmpty }
    public var observedItemCount: Int { files + folders + otherItems }
    public var itemCount: Int? { isComplete ? observedItemCount : nil }

    typealias VolumeID = DirectoryWalkScope.VolumeID
    struct Volume {
        let url: URL
        let expectedID: VolumeID?

        init(_ url: URL, expectedID: VolumeID? = nil) {
            self.url = url
            self.expectedID = expectedID
        }
    }

    /// Synchronous, read-only; run off the main actor. No names or paths are returned.
    public static func measure(cancelled: () -> Bool) -> TrashPreview {
        if cancelled() { return TrashPreview(cancelled: true) }
        var buffer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&buffer, MNT_NOWAIT)
        defer { free(buffer) }
        var volumes: [Volume] = []
        if let buffer, count > 0 {
            for var mount in UnsafeBufferPointer(start: buffer, count: Int(count)) {
                let kind = withUnsafeBytes(of: &mount.f_fstypename) {
                    String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
                }
                let url = withUnsafeBytes(of: &mount.f_mntonname) {
                    URL(fileURLWithFileSystemRepresentation: $0.baseAddress!.assumingMemoryBound(to: CChar.self),
                        isDirectory: true, relativeTo: nil)
                }
                guard eligibleMount(url, kind: kind, flags: mount.f_flags) else { continue }
                volumes.append(Volume(url, expectedID: id(mount)))
            }
        }
        var preview = measure(home: FileManager.default.homeDirectoryForCurrentUser, volumes: volumes,
                              uid: getuid(), cancelled: cancelled)
        if count <= 0 || buffer == nil { preview.issues[.unavailable, default: 0] += 1 }
        return preview
    }

    // Darwin's MNT_LOCAL means locally stored; MNT_DONTBROWSE excludes non-user mounts.
    // The writable Data member of the startup volume group is the one hidden exception.
    static func eligibleMount(_ url: URL, kind: String, flags: UInt32) -> Bool {
        guard flags & UInt32(MNT_LOCAL) != 0, flags & UInt32(MNT_AUTOMOUNTED | MNT_SNAPSHOT) == 0,
              !["autofs", "devfs", "volfs", "fdesc"].contains(kind),
              !url.pathComponents.contains(where: { $0.hasPrefix(".") }) else { return false }
        if url.path == "/System/Volumes/Data" { return kind == "apfs" }
        guard !url.path.hasPrefix("/System/Volumes/") else { return false }
        return flags & UInt32(MNT_DONTBROWSE) == 0
    }

    private static func id(_ fs: statfs) -> VolumeID {
        VolumeID(first: fs.f_fsid.val.0, second: fs.f_fsid.val.1)
    }

    static func volumeID(_ fd: Int32) -> VolumeID? {
        var fs = statfs()
        return fstatfs(fd, &fs) == 0 ? id(fs) : nil
    }

    /// Explicit anchors for fixtures. This overload never discovers mounts, home, or UID.
    static func measure(home: URL, volumes: [Volume], uid: uid_t,
                        volumeOf: (Int32) -> VolumeID? = volumeID, cancelled: () -> Bool) -> TrashPreview {
        var result = TrashPreview()
        struct EntryID: Hashable {
            let volume: VolumeID
            let inode: ino_t
        }
        var directories = Set<EntryID>(), hardLinks = Set<EntryID>()
        let flags = O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC

        func stop() -> Bool {
            if !result.cancelled { result.cancelled = cancelled() }
            return result.cancelled
        }
        func fail(_ error: Int32, missingMount: Bool = false) {
            let issue: Issue
            switch error {
            case EPERM, EACCES: issue = .permissionDenied
            case ENXIO, ENODEV, ESTALE, ENOTCONN: issue = .disconnected
            case ENOENT where missingMount: issue = .disconnected
            default: issue = .unavailable
            }
            result.issues[issue, default: 0] += 1
        }

        // Takes ownership of fd. Compare both st_dev and mount ID (APFS can share st_dev).
        func walk(_ fd: Int32, info: stat, volume: VolumeID, depth: Int) {
            guard directories.insert(EntryID(volume: volume, inode: info.st_ino)).inserted else {
                close(fd); return
            }
            guard let dir = fdopendir(fd) else { fail(errno); close(fd); return }
            defer { closedir(dir) }
            if depth > 0 { result.folders += 1 }
            while !stop() {
                errno = 0
                guard let entry = readdir(dir) else {
                    if errno != 0 { fail(errno) }
                    return
                }
                withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                    tuple.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { name in
                        if name[0] == 46 && (name[1] == 0 || (name[1] == 46 && name[2] == 0)) { return }
                        var s = stat()
                        guard fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { fail(errno); return }
                        guard s.st_dev == info.st_dev else { return }
                        switch s.st_mode & S_IFMT {
                        case S_IFREG:
                            result.files += 1
                            if s.st_nlink <= 1 || hardLinks.insert(EntryID(volume: volume, inode: s.st_ino)).inserted {
                                result.allocatedBytes += Int64(s.st_blocks) * 512
                            }
                        case S_IFDIR:
                            guard depth < 128 else { fail(EOVERFLOW); return }
                            let child = openat(fd, name, O_RDONLY | flags)
                            guard child >= 0 else { fail(errno); return }
                            var actual = stat()
                            guard fstat(child, &actual) == 0, let childVolume = volumeOf(child) else {
                                fail(errno); close(child); return
                            }
                            guard actual.st_dev == s.st_dev, actual.st_ino == s.st_ino else {
                                fail(EAGAIN); close(child); return
                            }
                            if childVolume == volume { walk(child, info: actual, volume: volume, depth: depth + 1) }
                            else { close(child) }
                        default: result.otherItems += 1
                        }
                    }
                }
            }
        }

        func scan(_ anchor: URL, external: Bool, expected: VolumeID?) {
            guard !stop() else { return }
            guard anchor.isFileURL, anchor.path.hasPrefix("/"), external || anchor.path != "/" else {
                fail(EINVAL); return
            }
            // Darwin rejects O_NOFOLLOW_ANY combined with O_NOFOLLOW.
            let base = anchor.withUnsafeFileSystemRepresentation { raw -> Int32 in
                guard let raw else { errno = EINVAL; return -1 }
                return open(raw, O_SEARCH | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            }
            guard base >= 0 else { fail(errno, missingMount: external); return }
            defer { close(base) }
            var origin = stat()
            guard fstat(base, &origin) == 0, let volume = volumeOf(base) else { fail(errno); return }
            if let expected, expected != volume { fail(ENODEV); return }

            var parent = base
            if external {
                parent = openat(base, ".Trashes", O_SEARCH | flags)
                guard parent >= 0 else { if errno != ENOENT { fail(errno) }; return }
            }
            defer { if external { close(parent) } }
            if external {
                var middle = stat()
                guard fstat(parent, &middle) == 0, let middleVolume = volumeOf(parent) else { fail(errno); return }
                guard middle.st_dev == origin.st_dev, middleVolume == volume else { fail(EXDEV); return }
            }
            let trash = openat(parent, external ? String(uid) : ".Trash", O_RDONLY | flags)
            guard trash >= 0 else { if errno != ENOENT { fail(errno) }; return }
            var info = stat()
            guard fstat(trash, &info) == 0, let trashVolume = volumeOf(trash) else {
                fail(errno); close(trash); return
            }
            guard info.st_dev == origin.st_dev, trashVolume == volume else { fail(EXDEV); close(trash); return }
            walk(trash, info: info, volume: volume, depth: 0)
        }

        scan(home, external: false, expected: nil)
        var seenMounts = Set<URL>()
        for mount in volumes {
            if stop() { break }
            if seenMounts.insert(mount.url).inserted { scan(mount.url, external: true, expected: mount.expectedID) }
        }
        return result
    }
}
