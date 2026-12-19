import CryptoKit
import Darwin
import FileIntakeNativeCore
import Foundation

enum ArchiveCopyError: LocalizedError {
    case destination, source, collision, verification, publish

    var errorDescription: String? {
        switch self {
        case .destination: "Choose an available external drive or Google Drive for Desktop folder, without symbolic links."
        case .source: "File changed, protected, synced, or unavailable locally. Review it again."
        case .collision: "Name already exists. Nothing was overwritten."
        case .verification: "The local copy could not be verified."
        case .publish: "Could not publish the verified copy without overwriting."
        }
    }
}

public struct ArchiveCopyDestination: Sendable {
    public let folder: URL
    private let device: dev_t
    private let inode: ino_t

    public static func selected(_ folder: URL) throws -> Self {
        guard folder.isFileURL else { throw ArchiveCopyError.destination }
        let volume = try folder.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsLocalKey])
        let external = volume.volumeIsLocal == true && volume.volumeIsInternal == false
        let cloudRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/CloudStorage", isDirectory: true).path + "/"
        let path = folder.path
        let drive = (path.hasPrefix(cloudRoot) && path.dropFirst(cloudRoot.count).hasPrefix("GoogleDrive-"))
            || path.hasPrefix("/Volumes/GoogleDrive") || path.hasPrefix("/Volumes/Google Drive")
        guard external || drive, !folder.pathComponents.contains("..") else {
            throw ArchiveCopyError.destination
        }
        return try Self(folder: folder)
    }

    // Internal initializer also permits a local test directory.
    init(folder: URL) throws {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw ArchiveCopyError.destination }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ArchiveCopyError.destination }
        self.folder = folder
        device = info.st_dev
        inode = info.st_ino
    }

    fileprivate func openDirectory() throws -> Int32 {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw ArchiveCopyError.destination }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == device, info.st_ino == inode else {
            close(fd)
            throw ArchiveCopyError.destination
        }
        return fd
    }
}

public struct ArchiveCopyService {
    private let store: FileActionStore

    public init(store: FileActionStore) { self.store = store }

    private func validate(_ record: FileRecord, target: URL) throws {
        guard ArchiveCopyPolicy.permits(record), Self.isLocal(record) else { throw ArchiveCopyError.source }
        let state = try store.loadProtectionState()
        try store.verifyProtection(record, state: state, renaming: false)
        try store.verifyUnprotected(target.path, state: state)
    }

    public static func isLocal(_ record: FileRecord) -> Bool {
        var info = stat()
        guard lstat(record.path, &info) == 0, matches(info, record) else { return false }
        let url = URL(fileURLWithPath: record.path, isDirectory: false)
        guard let values = try? url.resourceValues(forKeys: [.isAliasFileKey, .volumeIsLocalKey,
                                                             .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isAliasFile == false, values.volumeIsLocal == true,
              values.isUbiquitousItem != true, values.ubiquitousItemDownloadingStatus == nil,
              !FileManager.default.isUbiquitousItem(at: url)
        else { return false }
        return true
    }

    private static func matches(_ info: stat, _ record: FileRecord) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 &&
        info.st_flags & UInt32(SF_DATALESS) == 0 && info.st_blocks > 0 &&
        info.st_size == record.sizeBytes && ScanIdentity(info) == record.scanIdentity
    }

    // Run on a worker. Only the exclusive final rename commits an archive.
    public func copy(_ record: FileRecord, to destination: ArchiveCopyDestination,
                     progress: (Double) -> Void = { _ in }) throws -> URL {
        try Task.checkCancellation()
        let target = destination.folder.appendingPathComponent(record.name, isDirectory: false)
        try validate(record, target: target)
        let source = open(record.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard source >= 0 else { throw ArchiveCopyError.source }
        let input = FileHandle(fileDescriptor: source, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(source, &info) == 0, Self.matches(info, record) else { throw ArchiveCopyError.source }

        let dir = try destination.openDirectory()
        defer { close(dir) }
        let name = record.name
        guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
            throw ArchiveCopyError.collision
        }
        let stage = ".archive-\(UUID().uuidString).partial"
        let fd = openat(dir, stage, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var published = false
        defer {
            if !published && Self.ownsStage(dir: dir, stage: stage, fd: fd) {
                unlinkat(dir, stage, 0)
            }
            try? output.close()
        }

        func digest(_ handle: FileHandle, copying: Bool) throws -> SHA256.Digest {
            var hash = SHA256()
            var count: Int64 = 0
            while true {
                try Task.checkCancellation()
                guard let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty else { break }
                count += Int64(bytes.count)
                guard count <= record.sizeBytes else { throw ArchiveCopyError.verification }
                if copying { try output.write(contentsOf: bytes) }
                hash.update(data: bytes)
                progress((copying ? 0 : 0.5) + 0.5 * Double(count) / Double(record.sizeBytes))
            }
            guard count == record.sizeBytes else { throw ArchiveCopyError.verification }
            return hash.finalize()
        }

        let expected = try digest(input, copying: true)
        if let scanned = record.contentHash,
           expected.map({ String(format: "%02x", $0) }).joined() != scanned {
            throw ArchiveCopyError.source
        }
        try output.synchronize()
        try output.seek(toOffset: 0)
        guard fstat(fd, &info) == 0 else { throw ArchiveCopyError.verification }
        let snapshot = ScanIdentity(info)
        guard try digest(output, copying: false) == expected else { throw ArchiveCopyError.verification }
        try validate(record, target: target)
        let checked = try destination.openDirectory()
        close(checked)
        guard fstat(source, &info) == 0, Self.matches(info, record),
              Self.ownsStage(dir: dir, stage: stage, fd: fd),
              fstat(fd, &info) == 0, ScanIdentity(info) == snapshot else {
            throw ArchiveCopyError.verification
        }
        try Task.checkCancellation()
        guard renameatx_np(dir, stage, dir, name, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? ArchiveCopyError.collision : ArchiveCopyError.publish
        }
        published = true
        return target
    }

    private static func ownsStage(dir: Int32, stage: String, fd: Int32) -> Bool {
        var actual = stat(), named = stat()
        return fstat(fd, &actual) == 0 && fstatat(dir, stage, &named, AT_SYMLINK_NOFOLLOW) == 0
            && actual.st_dev == named.st_dev && actual.st_ino == named.st_ino && actual.st_nlink == 1
    }
}
