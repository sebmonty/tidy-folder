import CryptoKit
import Darwin
import Foundation
import FileIntakeNativeCore

public struct DuplicateRevalidation: Sendable {
    private struct Stamp: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanos: Int

        init(_ value: stat) throws {
            guard value.st_mode & S_IFMT == S_IFREG, value.st_nlink == 1, value.st_flags & UInt32(SF_DATALESS) == 0 else {
                throw Failure.unsafe
            }
            device = value.st_dev
            inode = value.st_ino
            size = value.st_size
            seconds = value.st_ctimespec.tv_sec
            nanos = value.st_ctimespec.tv_nsec
        }
    }

    private enum Failure: LocalizedError {
        case unsafe, differentMetadata
        var errorDescription: String? {
            switch self {
            case .unsafe: "Cannot verify a stable, distinct duplicate pair."
            case .differentMetadata: "Extended attributes differ. Kept both copies."
            }
        }
    }

    private let keeper: String
    private let copy: String
    private let keeperStamp: Stamp
    private let copyStamp: Stamp

    public init(keeper: String, copy: String, expectedHash: String,
                keeperIdentity: ScanIdentity? = nil, copyIdentity: ScanIdentity? = nil) throws {
        self.keeper = keeper
        self.copy = copy
        func inspect(_ path: String, _ identity: ScanIdentity?) throws -> (Stamp, [Data: Data]) {
            try Task.checkCancellation()
            let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw Failure.unsafe }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, identity == nil || identity == ScanIdentity(info) else { throw Failure.unsafe }
            let before = try Stamp(info)
            let attributes = try Self.attributes(fd)
            var hash = SHA256()
            while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                hash.update(data: data)
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == expectedHash,
                  fstat(fd, &info) == 0, try Stamp(info) == before else { throw Failure.unsafe }
            return (before, attributes)
        }
        let keeperAttributes: [Data: Data], copyAttributes: [Data: Data]
        (keeperStamp, keeperAttributes) = try inspect(keeper, keeperIdentity)
        (copyStamp, copyAttributes) = try inspect(copy, copyIdentity)
        guard keeperAttributes == copyAttributes else { throw Failure.differentMetadata }
        guard keeperStamp.device != copyStamp.device || keeperStamp.inode != copyStamp.inode else {
            throw Failure.unsafe
        }
        try checkPaths()
    }

    private static func attributes(_ fd: Int32) throws -> [Data: Data] {
        let length = flistxattr(fd, nil, 0, 0)
        guard (0...16384).contains(length) else { throw Failure.unsafe }
        if length == 0 { return [:] }
        var buffer = [CChar](repeating: 0, count: length)
        guard flistxattr(fd, &buffer, length, 0) == length, buffer.last == 0 else { throw Failure.unsafe }
        var values: [Data: Data] = [:]
        var remaining = 1024 * 1024
        var start = 0
        for end in buffer.indices where buffer[end] == 0 {
            guard end > start, values.count < 64 else { throw Failure.unsafe }
            let name = Array(buffer[start...end])
            let key = Data(name.dropLast().map { UInt8(bitPattern: $0) })
            let size = fgetxattr(fd, name, nil, 0, 0, 0)
            guard values[key] == nil, (0...remaining).contains(size) else { throw Failure.unsafe }
            var bytes = Data(count: size)
            let read = bytes.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, size, 0, 0) }
            guard read == size else { throw Failure.unsafe }
            values[key] = bytes
            remaining -= size
            start = end + 1
        }
        return values
    }

    public func checkPaths(copy path: String) throws {
        guard path == copy else { throw Failure.unsafe }
        try checkPaths()
    }

    public func checkPaths() throws {
        for (path, expected) in [(keeper, keeperStamp), (copy, copyStamp)] {
            var info = stat()
            guard lstat(path, &info) == 0, try Stamp(info) == expected else { throw Failure.unsafe }
        }
    }

}
