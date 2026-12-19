import Darwin
import Foundation

public struct ProjectReview: Identifiable, Sendable {
    public var id: URL { url }
    public let url: URL
    public fileprivate(set) var marker: String
    public let remote: ProjectReviewRemote
    public fileprivate(set) var outsideIndex: Int?
    public fileprivate(set) var bytes: Int64 = 0
    public fileprivate(set) var generated: Int64 = 0
    public fileprivate(set) var dependencies: Int64 = 0
    public fileprivate(set) var gitBytes: Int64 = 0
    public fileprivate(set) var latestWork: Date?
    public fileprivate(set) var secretNames = 0
    public fileprivate(set) var ignoreRules = false
    public fileprivate(set) var lfs = false
    public fileprivate(set) var skipped = 0

    public static let checklist = """
    1. Keep the original. Make a separate encrypted backup including hidden files, Git history, ignored and untracked files. Test a restore.
    2. For trusted projects, review changes, branches, stashes, nested repositories and LFS objects. Check secrets in files and history. Keep credentials and private data out of Git.
    3. Verify the destination and permissions. If appropriate, add the reviewed local repository in GitHub Desktop and publish privately. Confirm visibility, intended commits, branches and LFS uploads.
    4. Verify a fresh clone in another folder against the original, including submodules, assets and LFS content. Verify missing local-only items separately from the backup.
    """
}

public struct ProjectReviewProgress: Sendable {
    public fileprivate(set) var files = 0
    public fileprivate(set) var projects = 0
    public fileprivate(set) var skipped = 0
}

public struct ProjectReviewReport: Sendable {
    public fileprivate(set) var largest: [ProjectReview] = []
    public fileprivate(set) var progress = ProjectReviewProgress()
    public fileprivate(set) var cancelled = false
    public fileprivate(set) var unavailable = false
}

public enum ProjectReviewScan {
    private static let manifests: Set<String> = [
        "package.json", "Package.swift", "Cargo.toml", "go.mod", "pyproject.toml",
        "requirements.txt", "setup.py", "Pipfile", "Gemfile", "composer.json", "pom.xml",
        "build.gradle", "build.gradle.kts", "CMakeLists.txt", "pubspec.yaml", "mix.exs"
    ]
    private static let dependencies: Set<String> = [
        "node_modules", "vendor", ".venv", "venv", "Pods", "site-packages", ".pnpm-store"
    ]
    private static let generatedFolders: Set<String> = [
        ".build", "build", "dist", "target", "DerivedData", ".next", ".nuxt", ".gradle",
        ".cache", "__pycache__", ".pytest_cache", ".mypy_cache", ".turbo", "coverage"
    ]

    private static func sensitive(_ name: String) -> Bool {
        let lower = name.lowercased()
        return [".env", ".npmrc", ".netrc", "id_rsa", "id_ed25519", "credentials", "wallet.dat"].contains(lower)
            || lower.hasPrefix(".env.") || lower.contains("secret") || lower.contains("credentials.")
            || [".key", ".pem", ".p12", ".pfx", ".jks", ".keystore"].contains(where: lower.hasSuffix)
    }

    private enum Kind {
        case work, generated, dependency, git

        func child(_ name: String) -> Self {
            guard self == .work else { return self }
            if name == ".git" { return .git }
            if dependencies.contains(name) { return .dependency }
            if generatedFolders.contains(name) { return .generated }
            return .work
        }
    }

    public static func run(root: URL, cancelled: () -> Bool = { Task.isCancelled },
                           progress: (ProjectReviewProgress) -> Void = { _ in }) -> ProjectReviewReport {
        var report = ProjectReviewReport()
        let flags = O_DIRECTORY | O_RDONLY | O_NONBLOCK | O_CLOEXEC
        guard root.isFileURL, root.host?.isEmpty != false else {
            report.unavailable = true
            return report
        }
        // Foundation can preserve macOS's /var and /tmp aliases even after
        // resolvingSymlinksInPath(). Keep O_NOFOLLOW_ANY for the entire open.
        let path = root.path
        let systemAlias = path.hasPrefix("/var/") || path.hasPrefix("/tmp/")
        let base = open(systemAlias ? "/private" + path : path, flags | O_NOFOLLOW_ANY)
        guard base >= 0 else { report.unavailable = true; return report }
        var scope = DirectoryWalkScope()
        var fs = statfs(), origin = stat()
        guard fstatfs(base, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0,
              fstat(base, &origin) == 0, origin.st_flags & UInt32(SF_DATALESS) == 0,
              case .entered(let volume) = scope.enter(base) else {
            close(base)
            report.unavailable = true
            return report
        }

        var links = Set<ino_t>()
        let clock = ContinuousClock()
        var next = clock.now
        func rank(_ row: ProjectReview) {
            report.progress.projects += 1
            let index = report.largest.firstIndex {
                row.bytes > $0.bytes || (row.bytes == $0.bytes && row.url.path < $0.url.path)
            } ?? report.largest.count
            if index < 200 {
                report.largest.insert(row, at: index)
                if report.largest.count > 200 { report.largest.removeLast() }
            }
        }

        // Roll up the subtree once. A nested Git marker starts an independent
        // index scope; an ordinary nested manifest stays in its parent's scope.
        func visit(_ fd: Int32, path: String, depth: Int, kind: Kind,
                   parentGit: ProjectReviewGit?, prefix: String) -> ProjectReview? {
            guard let dir = fdopendir(fd) else {
                close(fd)
                report.progress.skipped += 1
                if depth == 0 { report.unavailable = true }
                return nil
            }
            defer { closedir(dir) }
            let local = kind == .work ? ProjectReviewGit.inspect(fd, device: origin.st_dev) : nil
            let git = local ?? parentGit
            let relative = local == nil ? prefix : ""
            let remote = local?.remote ?? (parentGit == nil ? .noMarker : .enclosingRepository)
            let skippedBefore = report.progress.skipped
            var marker: String? = local == nil ? nil : ".git"
            var outside = 0
            var row = ProjectReview(url: URL(fileURLWithPath: path, isDirectory: true),
                                    marker: "", remote: remote, outsideIndex: nil)
            while !cancelled() {
                if clock.now >= next {
                    progress(report.progress)
                    next = clock.now.advanced(by: .milliseconds(200))
                }
                errno = 0
                guard let entry = readdir(dir) else {
                    if errno != 0 { report.progress.skipped += 1 }
                    break
                }
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                        String(validatingCString: $0)
                    }
                }
                guard let name else { report.progress.skipped += 1; continue }
                if name == "." || name == ".." { continue }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_dev == origin.st_dev, info.st_flags & UInt32(SF_DATALESS) == 0 else {
                    report.progress.skipped += 1
                    continue
                }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    if kind == .work, name.hasSuffix(".xcodeproj"), marker == nil { marker = ".xcodeproj" }
                    if kind == .git, name == "lfs" { row.lfs = true }
                    guard depth < 128 else { report.progress.skipped += 1; continue }
                    let child = openat(fd, name, flags | O_NOFOLLOW)
                    var actual = stat()
                    guard child >= 0, fstat(child, &actual) == 0,
                          actual.st_dev == info.st_dev, actual.st_ino == info.st_ino,
                          case .entered = scope.enter(child, within: volume) else {
                        if child >= 0 { close(child) }
                        report.progress.skipped += 1
                        continue
                    }
                    let subpath = (path == "/" ? "" : path) + "/" + name
                    let subkind = kind.child(name)
                    let subprefix = git?.tracked == nil || subkind == .git ? "" : relative + name + "/"
                    guard let sub = visit(child, path: subpath, depth: depth + 1, kind: subkind,
                                          parentGit: subkind == .git ? nil : git, prefix: subprefix) else { continue }
                    row.bytes += sub.bytes
                    row.generated += sub.generated
                    row.dependencies += sub.dependencies
                    row.gitBytes += sub.gitBytes
                    row.secretNames += sub.secretNames
                    row.ignoreRules = row.ignoreRules || sub.ignoreRules
                    row.lfs = row.lfs || sub.lfs
                    if let date = sub.latestWork { row.latestWork = max(row.latestWork ?? date, date) }
                    if sub.remote == .enclosingRepository { outside += sub.outsideIndex ?? 0 }
                case S_IFREG:
                    report.progress.files += 1
                    let charged = info.st_nlink <= 1 || links.insert(info.st_ino).inserted
                    let bytes = charged ? Int64(info.st_blocks) * 512 : 0
                    row.bytes += bytes
                    if kind != .git, name != ".git" {
                        if let tracked = git?.tracked, !tracked.contains(relative + name) { outside += 1 }
                        if sensitive(name) { row.secretNames += 1 }
                    }
                    switch kind {
                    case .git: row.gitBytes += bytes
                    case .dependency: row.dependencies += bytes
                    case .generated: row.generated += bytes
                    case .work:
                        if name == ".git" { row.gitBytes += bytes; continue }
                        let date = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
                        row.latestWork = max(row.latestWork ?? date, date)
                        if manifests.contains(name) || name.hasSuffix(".csproj") || name.hasSuffix(".sln") {
                            marker = min(marker ?? name, name)
                        }
                        if name == ".gitignore" { row.ignoreRules = true }
                        if name == ".lfsconfig" { row.lfs = true }
                        if name == ".gitattributes",
                           let data = ProjectReviewGit.read(fd, name, device: origin.st_dev, limit: 128 * 1024),
                           data.range(of: Data("filter=lfs".utf8)) != nil { row.lfs = true }
                    }
                default: report.progress.skipped += 1
                }
            }
            row.skipped = report.progress.skipped - skippedBefore
            row.marker = marker ?? ""
            row.outsideIndex = git?.tracked == nil ? nil : outside
            if marker != nil, !cancelled() { rank(row) }
            return row
        }
        _ = visit(base, path: root.path, depth: 0, kind: .work, parentGit: nil, prefix: "")
        report.cancelled = cancelled()
        progress(report.progress)
        return report
    }
}
