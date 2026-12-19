import Darwin
import Foundation

public enum LocalModelScanner {
    public enum ScanError: LocalizedError {
        case unavailable

        public var errorDescription: String? {
            "Choose an accessible local folder. Links, cloud placeholders and network volumes are excluded."
        }
    }

    public static func scan(root: URL, cancelled: () -> Bool = { Task.isCancelled }) throws -> LocalModelInventory {
        // Keep this walk synchronous: the materialization policy belongs to
        // the current thread, which a Swift task can leave at an await.
        let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let previous = getiopolicy_np(policy, IOPOL_SCOPE_THREAD)
        guard previous >= 0,
              setiopolicy_np(policy, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
            throw ScanError.unavailable
        }
        defer { _ = setiopolicy_np(policy, IOPOL_SCOPE_THREAD, previous) }
        let walk = LocalModelWalk()
        try walk.run(root, cancelled: cancelled)
        if cancelled() { throw CancellationError() }
        return walk.ledger.inventory(at: Date(), skipped: walk.skipped, limited: walk.limited)
    }
}

private final class LocalModelWalk {
    private struct Manifest: Decodable {
        struct Descriptor: Decodable { let digest: String }
        let config: Descriptor?
        let layers: [Descriptor]
    }

    private let flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK
    private var scope = DirectoryWalkScope()
    private var remainingEntries = 200_000
    private var manifestBudget = 32 * 1024 * 1024
    private(set) var ledger = LocalModelLedger()
    private(set) var skipped = 0
    private(set) var limited = false

    private func excluded(_ name: String) -> Bool {
        name == "CloudStorage" || name == "Mobile Documents" || name == ".Trash" || name == ".Trashes"
    }

    private func available(_ info: stat) -> Bool {
        info.st_flags & UInt32(SF_DATALESS) == 0
    }

    func run(_ root: URL, cancelled: () -> Bool) throws {
        if cancelled() { throw CancellationError() }
        var info = stat()
        guard root.isFileURL, (root.host ?? "").isEmpty, root.path != "/",
              !root.pathComponents.contains(where: excluded), !root.path.contains("\0"),
              fstatat(AT_FDCWD, root.path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              info.st_mode & S_IFMT == S_IFDIR, available(info) else {
            throw LocalModelScanner.ScanError.unavailable
        }
        let fd = open(root.path, flags | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw LocalModelScanner.ScanError.unavailable }
        defer { close(fd) }
        var fs = statfs()
        guard fstatfs(fd, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0,
              case .entered(let volume) = scope.enter(fd) else {
            throw LocalModelScanner.ScanError.unavailable
        }
        try visit(fd, root, volume, depth: 0, store: nil, cancelled: cancelled)
    }

    // The blobs descriptor is held open by the parent for the manifest subtree.
    private struct Store {
        let blobs: Int32
        let parts: [String]
    }

    private func visit(_ fd: Int32, _ url: URL, _ volume: DirectoryWalkScope.VolumeID,
                       depth: Int, store: Store?, cancelled: () -> Bool) throws {
        let copy = dup(fd)
        guard copy >= 0, let dir = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            if depth == 0 { throw LocalModelScanner.ScanError.unavailable }
            skipped += 1
            return
        }
        defer { closedir(dir) }
        while !limited {
            if cancelled() { throw CancellationError() }
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { skipped += 1 }
                return
            }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: length + 1) { String(validatingCString: $0) }
            }
            guard let name else { skipped += 1; continue }
            if name == "." || name == ".." { continue }
            guard remainingEntries > 0, ledger.entries.count < 10_000 else { limited = true; return }
            remainingEntries -= 1
            var info = stat()
            guard !excluded(name), fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  available(info) else { skipped += 1; continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                guard depth < 64 else { skipped += 1; continue }
                let child = openat(fd, name, flags | O_DIRECTORY | O_NOFOLLOW)
                guard child >= 0 else { skipped += 1; continue }
                defer { close(child) }
                guard case .entered = scope.enter(child, within: volume) else { skipped += 1; continue }
                let folder = url.appendingPathComponent(name, isDirectory: true)
                if store == nil && name == "manifests" {
                    var blobsInfo = stat()
                    guard fstatat(fd, "blobs", &blobsInfo, AT_SYMLINK_NOFOLLOW) == 0,
                          blobsInfo.st_mode & S_IFMT == S_IFDIR, available(blobsInfo) else {
                        skipped += 1
                        continue
                    }
                    let blobs = openat(fd, "blobs", flags | O_DIRECTORY | O_NOFOLLOW)
                    guard blobs >= 0 else { skipped += 1; continue }
                    defer { close(blobs) }
                    var fs = statfs()
                    guard fstatfs(blobs, &fs) == 0, fs.f_fsid.val.0 == volume.first,
                          fs.f_fsid.val.1 == volume.second else { skipped += 1; continue }
                    try visit(child, folder, volume, depth: depth + 1,
                              store: Store(blobs: blobs, parts: []), cancelled: cancelled)
                } else {
                    let next = store.map { Store(blobs: $0.blobs, parts: $0.parts + [name]) }
                    try visit(child, folder, volume, depth: depth + 1, store: next, cancelled: cancelled)
                }
            case S_IFREG:
                if let store, store.parts.count >= 3 {
                    try readTag(fd, url, name, info, store, cancelled: cancelled)
                } else if name.lowercased().hasSuffix(".gguf") {
                    var item = LocalModelLedger.Entry(url: url.appendingPathComponent(name, isDirectory: false),
                                                      name: name, kind: .gguf)
                    ledger.record(info, in: &item)
                    ledger.entries.append(item)
                }
            case S_IFLNK: skipped += 1
            default: break
            }
        }
    }

    private func readTag(_ parent: Int32, _ folder: URL, _ tag: String, _ info: stat,
                         _ store: Store, cancelled: () -> Bool) throws {
        guard info.st_size > 0, info.st_size <= 512 * 1024 else { skipped += 1; return }
        let size = Int(info.st_size)
        guard size <= manifestBudget else { limited = true; return }
        manifestBudget -= size
        let fd = openat(parent, tag, flags | O_NOFOLLOW)
        guard fd >= 0 else { skipped += 1; return }
        defer { close(fd) }
        var current = stat()
        guard fstat(fd, &current) == 0, current.st_mode & S_IFMT == S_IFREG, available(current),
              current.st_ino == info.st_ino, current.st_dev == info.st_dev,
              current.st_size == info.st_size else { skipped += 1; return }
        var data = Data(count: size + 1)
        let count = data.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard count == size else { skipped += 1; return }
        data.removeLast()
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              !manifest.layers.isEmpty else { skipped += 1; return }

        var parts = store.parts[...]
        if parts.first == "registry.ollama.ai" {
            parts = parts.dropFirst()
            if parts.first == "library" { parts = parts.dropFirst() }
        }
        var item = LocalModelLedger.Entry(url: folder.appendingPathComponent(tag, isDirectory: false),
                                          name: parts.joined(separator: "/") + ":" + tag, kind: .ollama)
        var digests = Set(manifest.layers.map(\.digest))
        if let config = manifest.config { digests.insert(config.digest) }
        for digest in digests {
            if cancelled() { throw CancellationError() }
            let hex = digest.dropFirst(7)
            var blob = stat()
            guard digest.hasPrefix("sha256:"), hex.utf8.count == 64,
                  hex.allSatisfy({ $0.isASCII && $0.isHexDigit }),
                  fstatat(store.blobs, "sha256-" + hex, &blob, AT_SYMLINK_NOFOLLOW) == 0,
                  blob.st_mode & S_IFMT == S_IFREG, available(blob) else {
                item.missing += 1
                continue
            }
            ledger.record(blob, in: &item)
        }
        ledger.entries.append(item)
    }
}
