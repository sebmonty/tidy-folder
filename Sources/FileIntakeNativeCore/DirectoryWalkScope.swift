import Darwin

/// One ledger per walk, shared by every explicitly requested root.
struct DirectoryWalkScope {
    struct VolumeID: Hashable {
        let first: Int32
        let second: Int32
    }

    private struct DirectoryID: Hashable {
        let volume: VolumeID
        let inode: ino_t
    }

    enum Visit {
        case entered(VolumeID), alreadyVisited, otherVolume, unavailable
    }

    private var seen = Set<DirectoryID>()

    mutating func enter(_ fd: Int32, within parent: VolumeID? = nil) -> Visit {
        var fs = statfs()
        var info = stat()
        // APFS can present System and Data with the same st_dev even though
        // fstatfs identifies their distinct mounts. Inspect the opened folder.
        guard fstatfs(fd, &fs) == 0, fstat(fd, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR else { return .unavailable }
        let volume = VolumeID(first: fs.f_fsid.val.0, second: fs.f_fsid.val.1)
        if let parent, volume != parent { return .otherVolume }
        guard seen.insert(DirectoryID(volume: volume, inode: info.st_ino)).inserted else {
            return .alreadyVisited
        }
        return .entered(volume)
    }
}
