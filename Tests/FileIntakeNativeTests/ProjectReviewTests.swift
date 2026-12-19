@testable import FileIntakeNativeCore
import Darwin
import Foundation
import XCTest

final class ProjectReviewTests: XCTestCase {
    private let fm = FileManager.default

    private func fixture(_ body: (URL) throws -> Void) throws {
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try body(root)
    }

    @discardableResult
    private func write(_ root: URL, _ path: String, _ data: Data = Data("fixture".utf8)) throws -> URL {
        let file = root.appendingPathComponent(path, isDirectory: false)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        return file
    }

    private func allocation(_ url: URL) throws -> Int64 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        return Int64(info.st_blocks) * 512
    }

    func testAllocationAndActivityExcludeBuildNoiseAndDuplicateLinks() throws {
        try fixture { root in
            let manifest = try write(root, "workspace/app/Package.swift")
            let app = manifest.deletingLastPathComponent()
            let source = try write(app, "Sources/main.swift", Data(repeating: 1, count: 8192))
            let handle = try FileHandle(forWritingTo: source)
            try handle.truncate(atOffset: 128 << 20)
            try handle.close()
            try fm.linkItem(at: source, to: app.appendingPathComponent(".alias"))
            let old = Date(timeIntervalSince1970: 1_600_000_000)
            for file in [manifest, source] {
                try fm.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
            }
            let dep = try write(app, "node_modules/pkg/package.json", Data(repeating: 3, count: 32768))
            let build = try write(app, ".build/checkouts/demo/Package.swift")
            let git = try write(app, ".git/config", Data("[core]\nfsmonitor = unused\n".utf8))
            try write(root, ".hidden/tool/Cargo.toml")
            try fm.createSymbolicLink(at: app.appendingPathComponent("cycle"), withDestinationURL: root)

            let report = ProjectReviewScan.run(root: root)
            XCTAssertEqual(report.largest.map(\.url.lastPathComponent), ["app", "tool"])
            let row = try XCTUnwrap(report.largest.first)
            XCTAssertEqual(row.latestWork, old)
            XCTAssertEqual(row.remote, .noURL)
            XCTAssertEqual(row.dependencies, try allocation(dep))
            XCTAssertEqual(row.generated, try allocation(build))
            XCTAssertEqual(row.gitBytes, try allocation(git))
            XCTAssertEqual(row.bytes, try [manifest, source, dep, build, git].map(allocation).reduce(0, +))
            XCTAssertEqual(row.skipped, 1)
            XCTAssertEqual(report.progress.files, 7)
        }
    }

    func testRemoteHostAndRedaction() {
        func remote(_ value: String) -> ProjectReviewRemote {
            ProjectReviewGit.parseConfig("[remote \"origin\"]\n\turl = \(value)\n")
        }
        for value in ["git@github.com:team/repo.git", "ssh://git@github.com:22/team/repo",
                      "https://user:fixture-token@GitHub.com/team/repo.git"] {
            XCTAssertEqual(remote(value), .github)
        }
        for value in ["https://github.com@elsewhere.invalid/team/repo", "https://github.com.evil.invalid/team/repo",
                      "https://example.invalid/github.com/team/repo", "ext::github.com/team/repo",
                      "git@github.com.evil.invalid:team/repo"] {
            XCTAssertEqual(remote(value), .other)
        }
        XCTAssertEqual(ProjectReviewGit.parseConfig("[include]\npath = elsewhere\n[core]\nurl = https://github.com/a/b"), .noURL)
        XCTAssertFalse(ProjectReview.checklist.contains("fixture-token"))
        XCTAssertTrue(ProjectReview.checklist.contains("fresh clone"))
        XCTAssertTrue(ProjectReview.checklist.contains("privately"))
    }

    func testUnmatchedFilesAndNestedScopes() throws {
        try fixture { root in
            try write(root, ".git/config", Data("[remote \"origin\"]\nurl = https://user:fixture-token@github.com/a/b".utf8))
            // Two minimal v2 index records, with NUL padding to eight bytes.
            var index = Data("DIRC".utf8) + Data([0, 0, 0, 2, 0, 0, 0, 2])
            for name in ["child/package.json", "tracked"] {
                var entry = Data(repeating: 0, count: 61)
                entry.append(UInt8(name.utf8.count))
                entry.append(contentsOf: name.utf8)
                entry.append(Data(repeating: 0, count: 8 - entry.count % 8))
                index.append(entry)
            }
            index.append(Data(repeating: 0, count: 20))
            try write(root, ".git/index", index)
            try write(root, "tracked")
            try write(root, ".gitignore", Data(".env\n".utf8))
            try write(root, ".env", Data("fixture-secret".utf8))
            try write(root, ".gitattributes", Data("*.bin filter=lfs".utf8))
            try write(root, "child/package.json")
            try write(root, "child/untracked")
            try write(root, "separate/.git", Data("gitdir: ../.git".utf8))
            try write(root, "separate/file")
            let report = ProjectReviewScan.run(root: root)
            XCTAssertEqual(report.largest.count, 3)
            let row = try XCTUnwrap(report.largest.first { $0.url.path == root.path })
            XCTAssertEqual(row.remote, .github)
            XCTAssertEqual(row.outsideIndex, 4)
            XCTAssertEqual(row.secretNames, 1)
            XCTAssertTrue(row.ignoreRules)
            XCTAssertTrue(row.lfs)
            XCTAssertFalse(String(reflecting: report).contains("fixture-token"))
            XCTAssertFalse(String(reflecting: report).contains("fixture-secret"))
            let child = try XCTUnwrap(report.largest.first { $0.url.lastPathComponent == "child" })
            XCTAssertEqual(child.remote, .enclosingRepository)
            XCTAssertEqual(child.outsideIndex, 1)
            XCTAssertEqual(report.largest.first { $0.url.lastPathComponent == "separate" }?.remote, .unknown)
            XCTAssertNil(ProjectReviewGit.parseIndex(Data(index.dropLast())))
            index[7] = 4
            XCTAssertNil(ProjectReviewGit.parseIndex(index))
        }
    }

    func testNoFollowingLinksIncludesOrSpecialFiles() throws {
        try fixture { root in
            let outside = try write(root, "outside/config", Data("[remote \"origin\"]\nurl = git@github.com:a/b".utf8))
            let repo = root.appendingPathComponent("repo", isDirectory: true)
            try write(repo, ".git/index", Data("not an index".utf8))
            try fm.createSymbolicLink(at: repo.appendingPathComponent(".git/config"), withDestinationURL: outside)
            try fm.createSymbolicLink(at: repo.appendingPathComponent("external"), withDestinationURL: outside.deletingLastPathComponent())
            XCTAssertEqual(mkfifo(repo.appendingPathComponent(".gitattributes").path, 0o600), 0)
            let report = ProjectReviewScan.run(root: repo)
            let project = try XCTUnwrap(report.largest.first)
            XCTAssertEqual(project.remote, .unknown)
            XCTAssertNil(project.outsideIndex)
            XCTAssertEqual(project.skipped, 3)
            XCTAssertEqual(report.progress.files, 1)
            XCTAssertTrue(ProjectReviewScan.run(root: repo.appendingPathComponent("external")).unavailable)
        }
    }

    func testCancellationAndProgress() throws {
        try fixture { root in
            try write(root, "package.json")
            var updates = 0
            let report = ProjectReviewScan.run(root: root, cancelled: { updates > 0 }, progress: { _ in updates += 1 })
            XCTAssertTrue(report.cancelled)
            XCTAssertTrue(report.largest.isEmpty)
            XCTAssertTrue(ProjectReviewScan.run(root: root.appendingPathComponent("missing")).unavailable)
        }
    }
}
