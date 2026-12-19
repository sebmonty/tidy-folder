import Darwin
import Foundation

public struct SavedScanInfo: Identifiable, Sendable, Codable {
    public let id: UUID
    public let scope: URL
    public let started: Date
    public let finished: Date
    public let bytes: Int64
    public let files: Int
}

public struct SavedScan: Sendable, Codable {
    public let info: SavedScanInfo
    public let report: DriveFolderReport

    public init(id: UUID, scope: URL, started: Date, finished: Date, report: DriveFolderReport) {
        info = SavedScanInfo(id: id, scope: scope, started: started, finished: finished,
                             bytes: report.progress.bytes, files: report.progress.files)
        self.report = report
    }
}

/// Only the injected app directory is opened. URLs in a report are inert metadata.
public struct SavedScanStore: Sendable {
    private let directory: URL
    private static let suffix = ".tidyscan"
    private static let maxBytes = 16 * 1024 * 1024

    public init(directory: URL) {
        self.directory = directory
    }

    private struct Document: Codable {
        let version: Int
        let scan: SavedScan
    }

    public func save(_ scan: SavedScan) throws {
        let info = scan.info
        let bounded = SavedScan(id: info.id, scope: info.scope, started: info.started,
                                finished: info.finished, report: scan.report.boundedForStorage)
        let data = try JSONEncoder().encode(Document(version: 1, scan: bounded))
        guard data.count <= Self.maxBytes else { throw POSIXError(.EFBIG) }
        let dir = try openDirectory(create: true)
        defer { close(dir) }
        let name = info.id.uuidString + Self.suffix
        let stage = "." + UUID().uuidString + ".partial"
        let fd = openat(dir, stage, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw systemError() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var published = false
        defer {
            if !published { unlinkat(dir, stage, 0) }
            try? handle.close()
        }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        // Replace only a previous, valid snapshot for this UUID.
        do { _ = try read(info.id, in: dir) }
        catch let error as POSIXError where error.code == .ENOENT {
            guard renameatx_np(dir, stage, dir, name, UInt32(RENAME_EXCL)) == 0 else { throw systemError() }
            published = true
            return
        }
        guard renameat(dir, stage, dir, name) == 0 else { throw systemError() }
        published = true
    }

    public func list() throws -> [SavedScanInfo] {
        let fd: Int32
        do { fd = try openDirectory() }
        catch let error as POSIXError where error.code == .ENOENT { return [] }
        guard let stream = fdopendir(fd) else {
            let error = systemError()
            close(fd)
            throw error
        }
        defer { closedir(stream) }
        var results: [SavedScanInfo] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw systemError() }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(decodingCString: UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self), as: UTF8.self)
                }
            }
            guard name.hasSuffix(Self.suffix),
                  let id = UUID(uuidString: String(name.dropLast(Self.suffix.count))),
                  name == id.uuidString + Self.suffix else { continue }
            // A damaged or newer snapshot must not hide other saved scans.
            if let info = try? read(id, in: fd).info { results.append(info) }
        }
        return results.sorted {
            $0.finished == $1.finished ? $0.id.uuidString < $1.id.uuidString : $0.finished > $1.finished
        }
    }

    public func load(_ id: UUID) throws -> SavedScan {
        let dir = try openDirectory()
        defer { close(dir) }
        return try read(id, in: dir)
    }

    public func remove(_ id: UUID) throws {
        let dir = try openDirectory()
        defer { close(dir) }
        _ = try read(id, in: dir)
        guard unlinkat(dir, id.uuidString + Self.suffix, 0) == 0 else { throw systemError() }
    }

    private func read(_ id: UUID, in dir: Int32) throws -> SavedScan {
        let fd = openat(dir, id.uuidString + Self.suffix, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw systemError() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == geteuid(),
              s.st_nlink == 1, s.st_size > 0, s.st_size <= Self.maxBytes, s.st_flags & UInt32(SF_DATALESS) == 0,
              let data = try handle.read(upToCount: Int(s.st_size)), data.count == s.st_size
        else { throw CocoaError(.fileReadCorruptFile) }
        let document = try JSONDecoder().decode(Document.self, from: data)
        let scan = document.scan
        guard document.version == 1, scan.info.id == id,
              scan.info.bytes == scan.report.progress.bytes, scan.info.files == scan.report.progress.files
        else { throw CocoaError(.fileReadCorruptFile) }
        return scan
    }

    private func openDirectory(create: Bool = false) throws -> Int32 {
        guard directory.isFileURL, [nil, "", "localhost"].contains(directory.host),
              directory.path.hasPrefix("/"), !directory.path.utf8.contains(0) else { throw POSIXError(.EINVAL) }
        var parts = directory.path.split(separator: "/")
        guard let first = parts.first, !parts.contains(".."), !parts.contains(".") else { throw POSIXError(.EINVAL) }
        // macOS temporary directories use the system /var and /tmp aliases.
        if first == "var" || first == "tmp" { parts.insert("private", at: 0) }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        var missing: [Substring] = []
        var fd = open("/" + parts.joined(separator: "/"), flags)
        while fd < 0 && errno == ENOENT && create && !parts.isEmpty {
            missing.append(parts.removeLast())
            fd = open("/" + parts.joined(separator: "/"), flags)
        }
        guard fd >= 0 else { throw systemError() }
        do {
            while true {
                var fs = statfs()
                guard fstatfs(fd, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0 else { throw POSIXError(.EACCES) }
                guard let component = missing.popLast() else { break }
                let name = String(component)
                guard mkdirat(fd, name, 0o700) == 0 || errno == EEXIST else { throw systemError() }
                let next = openat(fd, name, flags)
                guard next >= 0 else { throw systemError() }
                close(fd)
                fd = next
            }
            var s = stat()
            guard fstat(fd, &s) == 0, s.st_uid == geteuid(), s.st_mode & 0o022 == 0 else { throw POSIXError(.EACCES) }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private func systemError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

private extension DriveFolderReport {
    var boundedForStorage: Self {
        let folders = DriveFolderScan.resultLimit
        let files = DriveFolderScan.fileResultLimit
        return Self(largest: Array(largest.prefix(folders)), review: Array(review.prefix(folders)),
                    children: Array(children.prefix(folders)), largestFiles: Array(largestFiles.prefix(files)),
                    progress: progress, cancelled: cancelled, skippedReasons: skippedReasons,
                    skippedEntries: Array(skippedEntries.prefix(folders)), reviewCoveredBytes: reviewCoveredBytes,
                    reviewFolderCount: reviewFolderCount, childrenByAge: Array(childrenByAge.prefix(folders)),
                    olderFiles: Array(olderFiles.prefix(files)), frames: frames,
                    renderFolders: Array(renderFolders.prefix(folders)))
    }
}
