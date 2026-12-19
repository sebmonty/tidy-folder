@testable import FileIntakeNativeCore
import Darwin
import Foundation
import XCTest

final class FolderEvidenceTests: XCTestCase {
    private let fm = FileManager.default
    private let now = 1_700_000_000
    private var cutoff: Int { now - 180 * 86400 }

    private func fixture(_ body: (URL) throws -> Void) throws {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try body(root)
    }

    @discardableResult
    private func file(_ root: URL, _ relative: String, _ size: Int = 8192, m: Int? = nil, a: Int? = nil) throws -> Int64 {
        let url = root.appendingPathComponent(relative, isDirectory: false)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 37, count: size).write(to: url)
        var dates = [timeval(tv_sec: a ?? now, tv_usec: 0), timeval(tv_sec: m ?? now, tv_usec: 0)]
        XCTAssertEqual(utimes(url.path, &dates), 0)
        var s = stat()
        XCTAssertEqual(lstat(url.path, &s), 0)
        return Int64(s.st_blocks) * 512
    }

    private func scan(_ root: URL, protected: Set<String> = [], inventory: ((ScanInventoryEntry) -> Void)? = nil) -> DriveFolderReport {
        DriveFolderScan.measure(roots: [root], protectedPaths: protected, inventory: inventory, cancelled: { false },
                                progress: { _ in }, asOf: Date(timeIntervalSince1970: Double(now)),
                                locationRoot: { _ in "/users/test" })
    }

    func testBottomUpDatesInclusiveCutoffHardLinksAndDownloadEvidence() throws {
        try fixture { root in
            let pkg = try file(root, "Downloads/Installers/Release.DMG", m: cutoff, a: now + 123)
            let pkgURL = root.appendingPathComponent("Downloads/Installers/Release.DMG")
            try fm.linkItem(at: pkgURL, to: root.appendingPathComponent("Downloads/Installers/COPY.dmg"))
            let fresh = try file(root, "Downloads/Installers/new.pkg", m: cutoff + 1, a: cutoff - 100)
            let old = try file(root, "Downloads/manual.txt", m: cutoff - 1, a: cutoff)
            let outside = try file(root, "Documents/outside.zip", m: cutoff - 1)
            try fm.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: false)
            try fm.createSymbolicLink(at: root.appendingPathComponent("Downloads/link"), withDestinationURL: pkgURL)
            var events: [ScanInventoryEntry] = []
            let report = scan(root) { events.append($0) }
            let downloads = try XCTUnwrap(report.children.first { $0.url.lastPathComponent == "Downloads" })
            XCTAssertEqual(downloads.bytes, pkg + fresh + old)
            XCTAssertEqual(downloads.olderBytes, pkg + old)
            XCTAssertEqual(downloads.downloadPackageBytes, pkg)
            XCTAssertEqual(downloads.latestModified, Date(timeIntervalSince1970: Double(cutoff + 1)))
            XCTAssertEqual(downloads.latestAccessed, Date(timeIntervalSince1970: Double(now + 123)))
            XCTAssertEqual(downloads.files, 4)
            XCTAssertEqual(report.progress.bytes, downloads.bytes + outside)
            XCTAssertEqual(report.children.first { $0.url.lastPathComponent == "Documents" }?.downloadPackageBytes, 0)
            let empty = try XCTUnwrap(report.children.first { $0.url.lastPathComponent == "empty" })
            XCTAssertNil(empty.latestModified); XCTAssertNil(empty.latestAccessed)
            XCTAssertEqual(Set(report.review.map { $0.url.lastPathComponent }), ["Downloads", "Installers"])
            XCTAssertEqual(report.reviewCoveredBytes, downloads.bytes)
            XCTAssertEqual(report.reviewFolderCount, 2)
            XCTAssertEqual(events.filter { $0.kind == "file" }.count, 5)
            XCTAssertEqual(events.filter { $0.kind == "folder" }.count, report.progress.folders)
            XCTAssertEqual(events.last?.path, root.path)
            XCTAssertEqual(events.last?.allocatedBytes, report.progress.bytes)
            XCTAssertEqual(events.filter { $0.note?.hasPrefix("Hard link") == true }.count, 1)
            XCTAssertEqual(Set(events.map(\.path)).count, events.count)
            XCTAssertFalse(events.contains { $0.path.hasSuffix("/link") })
        }
    }

    func testProtectedAndSensitiveBranchesDoNotSuppressEligibleSiblings() throws {
        try fixture { root in
            let safe = try file(root, "Downloads/Safe/setup.pkg", m: cutoff)
            try file(root, "Downloads/Private/only.zip", m: cutoff)
            try file(root, "Library/Caches/app.safe/cache")
            try file(root, "Library/Caches/app.private/library.photoslibrary/originals/photo")
            try file(root, "Downloads/Keep/My Backup.zip", m: cutoff)
            try file(root, "Downloads/Taxes/Tax Return.zip", m: cutoff)
            try file(root, "Library/Caches/secure/nested/vault.kdbx")
            try file(root, "Backups.backupdb/archive/node_modules/valuable")
            let report = scan(root, protected: ["/System/Volumes/Data/Users/TEST/Downloads/Private/only.zip"])
            let names = Set(report.review.map { $0.url.lastPathComponent })
            XCTAssertEqual(names, ["Safe", "app.safe"])
            XCTAssertEqual(report.reviewFolderCount, 2)
            let safeCache = try XCTUnwrap(report.review.first { $0.url.lastPathComponent == "app.safe" })
            XCTAssertEqual(safeCache.advice?.category, "App cache")
            XCTAssertEqual(report.reviewCoveredBytes, safe + safeCache.bytes)
            XCTAssertNil(report.children.first { $0.url.lastPathComponent == "Downloads" }?.advice)
            XCTAssertEqual(scan(root, protected: ["/"]).reviewFolderCount, 0)
        }
    }

    func testSiblingManifestEvidenceIsLocalAndSymlinksAreNotIndicators() throws {
        try fixture { root in
            try file(root, "app/node_modules/lib/bin")
            try file(root, "app/package.json")
            try file(root, "app/yarn.lock")
            try file(root, "other/node_modules/dep")
            try file(root, "server/.venv/pyvenv.cfg")
            try file(root, "server/requirements.txt")
            try file(root, "server/venv/notes.txt")
            try file(root, "client/.build/debug/product")
            try file(root, "client/Package.swift")
            try fm.createSymbolicLink(at: root.appendingPathComponent("other/package.json"),
                                      withDestinationURL: root.appendingPathComponent("app/package.json"))
            let rows = scan(root).review
            func advice(_ path: String) throws -> FolderAdvice {
                try XCTUnwrap(rows.first { $0.url.path == root.path + "/" + path }?.advice)
            }
            XCTAssertTrue(try advice("app/node_modules").reason.contains("package.json and a package-manager lockfile"))
            XCTAssertTrue(try advice("other/node_modules").reason.contains("No adjacent"))
            XCTAssertTrue(try advice("server/.venv").reason.contains("adjacent dependency specification was observed"))
            XCTAssertTrue(try advice("client/.build").reason.contains("Adjacent Package.swift observed"))
            XCTAssertFalse(rows.contains { $0.url.lastPathComponent == "venv" })
            XCTAssertTrue(rows.allSatisfy { !($0.advice?.recovery.isEmpty ?? true) })
        }
    }

    func testUnionAndFindingCountIncludeUndisplayedChildren() throws {
        try fixture { root in
            let n = DriveFolderScan.resultLimit + 3
            var allocation: Int64 = 0
            for i in 0..<n { allocation += try file(root, "Library/Caches/app-\(i)/cache") }
            let report = scan(root)
            XCTAssertEqual(report.review.count, DriveFolderScan.resultLimit)
            XCTAssertEqual(report.reviewFolderCount, n + 1)
            XCTAssertEqual(report.reviewCoveredBytes, allocation)
            XCTAssertEqual(report.progress.bytes, allocation)
            let disjoint = scan(root, protected: ["/Users/test/Library/Caches/protected"])
            XCTAssertEqual(disjoint.review.count, DriveFolderScan.resultLimit)
            XCTAssertEqual(disjoint.reviewFolderCount, n)
            XCTAssertEqual(disjoint.reviewCoveredBytes, allocation)
        }
    }

    func testPersonalFoldersRequireLargeOldAllocationAndAVerifiedBackup() throws {
        try fixture { root in
            let base = root.appendingPathComponent("Movies/Independent Film/clip.mov")
            let bytes = try file(root, "Movies/Independent Film/clip.mov", 8 << 20, m: cutoff)
            XCTAssertGreaterThan(bytes, 0)
            XCTAssertEqual(scan(root).reviewFolderCount, 0)
            // APFS clones let the fixture accumulate observed allocation without writing a large media library.
            for i in 1..<32 {
                let copy = base.deletingLastPathComponent().appendingPathComponent("clip-\(i).mov")
                if clonefile(base.path, copy.path, 0) != 0 {
                    if errno == ENOTSUP || errno == EXDEV { throw XCTSkip("Fixture filesystem does not support clones") }
                    return XCTFail("Could not clone fixture: errno \(errno)")
                }
            }
            let report = scan(root)
            let row = try XCTUnwrap(report.review.first)
            XCTAssertEqual(report.reviewFolderCount, 1)
            XCTAssertEqual(row.url.lastPathComponent, "Independent Film")
            XCTAssertEqual(row.olderBytes, bytes * 32)
            let advice = try XCTUnwrap(row.advice)
            XCTAssertEqual(advice.category, "Personal archive review")
            XCTAssertTrue(advice.recovery.contains("verify a separate backup"))
            XCTAssertEqual(scan(root, protected: ["/Users/test/Movies/Independent Film/clip.mov"]).reviewFolderCount, 0)
        }
    }

    func testInventoryExclusionsAndBoundedPathErrors() throws {
        try fixture { root in
            let kept = try file(root, "listed")
            try file(root, "writer.partial")
            try file(root, "excluded/subtree/output")
            let subtree = root.appendingPathComponent("excluded/subtree", isDirectory: true)
            let missing = (0...DriveFolderScan.resultLimit).map { root.appendingPathComponent("missing-\($0)") }
            var events: [ScanInventoryEntry] = []
            let report = DriveFolderScan.run(roots: [root, subtree] + missing,
                excludedPaths: ["/System/Volumes/Data" + root.path + "/writer.partial", root.path + "/excluded"],
                inventory: { events.append($0) }, cancelled: { false }, progress: { _ in })
            XCTAssertEqual(report.progress.bytes, kept)
            XCTAssertEqual(report.progress.files, 1)
            XCTAssertEqual(report.progress.folders, 1)
            XCTAssertEqual(report.skippedReasons, ["Disappeared": missing.count])
            XCTAssertEqual(report.skippedEntries.count, DriveFolderScan.resultLimit)
            XCTAssertEqual(events.filter { $0.kind == "skipped" }.count, missing.count)
            XCTAssertEqual(events.filter { $0.kind != "skipped" }.map(\.path), [root.path + "/listed", root.path])
            XCTAssertEqual(report.progress.skipped, report.skippedReasons.values.reduce(0, +))
        }
    }

    func testLargestFilesInspectEntireScopeWithCapDedupAndPathTies() throws {
        try fixture { root in
            let large = try file(root, "ordinary/large.mov", 131072)
            try fm.linkItem(at: root.appendingPathComponent("ordinary/large.mov"), to: root.appendingPathComponent("ordinary/linked.mov"))
            try fm.createSymbolicLink(at: root.appendingPathComponent("symlink"), withDestinationURL: root.appendingPathComponent("ordinary/large.mov"))
            var tied: [String] = []
            for i in (0..<65).reversed() {
                let path = (i.isMultiple(of: 2) ? "same/" : "same-prefix/") + String(format: "%03d", i)
                try file(root, path)
                tied.append(root.path + "/" + path)
            }
            let report = scan(root, protected: ["/"])
            XCTAssertTrue(report.review.isEmpty)
            XCTAssertEqual(report.largestFiles.count, 50)
            let first = try XCTUnwrap(report.largestFiles.first)
            XCTAssertEqual(first.allocatedBytes, large)
            XCTAssertTrue(first.path.hasPrefix(root.path + "/ordinary/"))
            XCTAssertEqual(first.modified, Date(timeIntervalSince1970: Double(now)))
            XCTAssertEqual(report.largestFiles.dropFirst().map(\.path), Array(tied.sorted().prefix(49)))
            XCTAssertTrue(report.largestFiles.allSatisfy { $0.kind == "file" && $0.note == nil })
        }
    }
}
