import Darwin
import Foundation

public enum ProjectReviewRemote: Sendable {
    case noMarker, enclosingRepository, unknown, noURL, other, github
}

// Only literal, local evidence. Never launch Git, resolve gitdir pointers, expand
// includes, consult credential helpers or return config strings to the caller.
struct ProjectReviewGit {
    let remote: ProjectReviewRemote
    let tracked: Set<String>?

    static func inspect(_ fd: Int32, device: dev_t) -> Self? {
        var marker = stat()
        guard fstatat(fd, ".git", &marker, AT_SYMLINK_NOFOLLOW) == 0 else {
            return errno == ENOENT ? nil : Self(remote: .unknown, tracked: nil)
        }
        guard marker.st_mode & S_IFMT == S_IFDIR, marker.st_dev == device,
              marker.st_flags & UInt32(SF_DATALESS) == 0 else {
            return Self(remote: .unknown, tracked: nil)
        }
        let git = openat(fd, ".git", O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard git >= 0 else { return Self(remote: .unknown, tracked: nil) }
        defer { close(git) }
        var actual = stat()
        guard fstat(git, &actual) == 0, actual.st_dev == device, actual.st_ino == marker.st_ino else {
            return Self(remote: .unknown, tracked: nil)
        }
        let config = read(git, "config", device: device, limit: 256 * 1024)
        let index = read(git, "index", device: device, limit: 16 * 1024 * 1024)
        return Self(remote: config.flatMap { String(data: $0, encoding: .utf8) }.map(parseConfig) ?? .unknown,
                    tracked: index.flatMap(parseIndex))
    }

    static func read(_ fd: Int32, _ path: String, device: dev_t, limit: Int) -> Data? {
        // Only open a single regular, resident filename relative to a pinned directory.
        var before = stat()
        guard !path.contains("/"), fstatat(fd, path, &before, AT_SYMLINK_NOFOLLOW) == 0,
              before.st_mode & S_IFMT == S_IFREG, before.st_dev == device,
              before.st_flags & UInt32(SF_DATALESS) == 0, before.st_nlink == 1,
              before.st_size > 0, before.st_size <= limit else { return nil }
        let file = openat(fd, path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var actual = stat()
        guard fstat(file, &actual) == 0, actual.st_dev == device,
              actual.st_ino == before.st_ino, actual.st_mode & S_IFMT == S_IFREG,
              actual.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: limit + 1),
              data.count == before.st_size else { return nil }
        return data
    }

    static func parseConfig(_ config: String) -> ProjectReviewRemote {
        var inRemote = false
        var result = ProjectReviewRemote.noURL
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inRemote = line.lowercased().hasPrefix("[remote \"") && line.hasSuffix("\"]")
                continue
            }
            guard inRemote, let equal = line.firstIndex(of: "="),
                  line[..<equal].trimmingCharacters(in: .whitespaces).lowercased() == "url" else { continue }
            var value = line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.first == "\"", value.last == "\"" {
                value.removeFirst()
                value.removeLast()
            }
            result = .other
            guard !value.contains(where: \.isWhitespace), !value.contains("\\") else { continue }
            if value.contains("://") {
                guard let url = URLComponents(string: value),
                      ["http", "https", "ssh", "git"].contains(url.scheme?.lowercased() ?? ""),
                      url.percentEncodedHost?.lowercased() == "github.com",
                      url.path.split(separator: "/").count >= 2 else { continue }
                return .github
            }
            let parts = value.split(separator: ":", maxSplits: 1)
            if parts.count == 2, ["git@github.com", "github.com"].contains(parts[0].lowercased()),
               parts[1].split(separator: "/").count >= 2 { return .github }
        }
        return result
    }

    // Common full SHA-1 indexes only. Names are a hint, never a clean-status
    // check. Unsupported formats, split indexes and conflicts fail closed.
    static func parseIndex(_ data: Data) -> Set<String>? {
        guard data.count >= 32, data.starts(with: "DIRC".utf8) else { return nil }
        func number(_ offset: Int) -> Int {
            data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
        }
        let version = number(4), count = number(8), end = data.count - 20
        guard version == 2 || version == 3, count <= 200_000 else { return nil }
        var offset = 12
        var names = Set<String>()
        for _ in 0..<count {
            guard offset + 62 < end, !Task.isCancelled else { return nil }
            let flags = Int(data[offset + 60]) << 8 | Int(data[offset + 61])
            let length = flags & 0xfff
            let start = offset + 62 + (flags & 0x4000 == 0 ? 0 : 2)
            guard flags & 0x3000 == 0, length > 0, length < 0xfff,
                  start + length < end, data[start + length] == 0,
                  let path = String(data: data[start..<(start + length)], encoding: .utf8) else { return nil }
            names.insert(path)
            offset += ((start - offset + length + 8) / 8) * 8
        }
        while offset < end {
            guard offset + 8 <= end, (65...90).contains(data[offset]) else { return nil }
            offset += 8 + number(offset + 4)
        }
        return offset == end ? names : nil
    }
}
