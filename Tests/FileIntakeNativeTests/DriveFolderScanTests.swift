@testable import FileIntakeNativeCore
import Darwin
import Foundation
import XCTest

final class DriveFolderScanTests: XCTestCase {
    private let fm = FileManager.default

    private func fixture(_ body: (URL) throws -> Void) throws {
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: url) }
        try body(url)
    }

    func testAllocatedBytesHiddenDescendantsAndLinks() throws {
        try fixture { root in
            let top = root.appendingPathComponent(".hidden", isDirectory: true)
            let nested = top.appendingPathComponent("node_modules", isDirectory: true)
            let empty = root.appendingPathComponent("empty", isDirectory: true)
            try fm.createDirectory(at: nested, withIntermediateDirectories: true)
            try fm.createDirectory(at: empty, withIntermediateDirectories: false)
            let file = nested.appendingPathComponent(".data")
            try Data(repeating: 3, count: 8192).write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 32 << 20)
            try handle.close()
            try fm.linkItem(at: file, to: nested.appendingPathComponent("alias"))
            try fm.createSymbolicLink(at: nested.appendingPathComponent("loop"), withDestinationURL: root)
            var s = stat()
            XCTAssertEqual(lstat(file.path, &s), 0)
            let report = DriveFolderScan.run(roots: [root, root], cancelled: { false }, progress: { _ in })
            XCTAssertEqual(report.progress.bytes, Int64(s.st_blocks) * 512)
            XCTAssertEqual(report.progress.files, 2)
            XCTAssertEqual(report.progress.skipped, 0)
            XCTAssertFalse(report.cancelled)
            XCTAssertEqual(report.children.map(\.url), [top, empty])
            XCTAssertEqual(report.largest.map(\.url), [top, nested, empty])
            XCTAssertEqual(report.children.first?.bytes, report.progress.bytes)
            let policy = FolderReviewPolicy(protectedPaths: [])
            XCTAssertEqual(report.review.map(\.url), [top, nested].filter { policy.hint(for: $0) != nil })
            let protected = DriveFolderScan.run(roots: [root], protectedPaths: [nested.path],
                                                cancelled: { false }, progress: { _ in })
            XCTAssertTrue(protected.largest.contains { $0.url == nested })
            XCTAssertFalse(protected.review.contains { $0.url == nested })
        }
    }

    func testDepthAndRootErrorsPropagate() throws {
        try fixture { root in
            var deep = root
            for _ in 0..<130 { deep.appendPathComponent("d", isDirectory: true) }
            try fm.createDirectory(at: deep, withIntermediateDirectories: true)
            let result = DriveFolderScan.run(roots: [root, root.appendingPathComponent("missing")],
                                             cancelled: { false }, progress: { _ in })
            XCTAssertEqual(result.progress.skipped, 2)
            XCTAssertEqual(result.skippedReasons, ["Depth": 1, "Disappeared": 1])
            XCTAssertEqual(Set(result.skippedEntries.compactMap(\.note)), ["Depth", "Disappeared"])
            XCTAssertEqual(result.children.first?.skipped, 1)
            XCTAssertTrue(result.largest.allSatisfy { $0.skipped == 1 })
        }
    }

    func testStartupMountBoundaryWithDirectoryDescriptorsOnly() throws {
        // Metadata probe only: never enumerate the startup disk or a home folder.
        let system = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard system >= 0 else { throw XCTSkip("No startup root") }
        defer { close(system) }
        let data = open("/System/Volumes/Data", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard data >= 0 else { throw XCTSkip("No startup Data mount") }
        defer { close(data) }
        var scope = DirectoryWalkScope()
        guard case let .entered(os) = scope.enter(system) else { return XCTFail("Missing system mount") }
        var a = statfs(), b = statfs()
        guard fstatfs(system, &a) == 0, fstatfs(data, &b) == 0,
              a.f_fsid.val != b.f_fsid.val else { throw XCTSkip("Not separate mounts") }
        guard case .otherVolume = scope.enter(data, within: os) else { return XCTFail("Crossed Data mount") }
        guard case .entered = scope.enter(data) else { return XCTFail("Explicit Data root was lost") }
        guard case .alreadyVisited = scope.enter(data) else { return XCTFail("Repeated Data root") }
    }

    func testOverlappingBackingAndVisibleRootsCountFilesOnceInEitherOrder() throws {
        try fixture { root in
            let backing = root.appendingPathComponent("Data", isDirectory: true)
            let users = backing.appendingPathComponent("Users", isDirectory: true)
            try fm.createDirectory(at: users, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 8192).write(to: users.appendingPathComponent("document"))
            try Data(repeating: 2, count: 4096).write(to: root.appendingPathComponent("system-file"))
            func scan(_ roots: [URL]) -> DriveFolderReport {
                DriveFolderScan.run(roots: roots, cancelled: { false }, progress: { _ in })
            }
            let expected = scan([root]).progress
            XCTAssertEqual(expected.files, 2)
            XCTAssertGreaterThan(expected.bytes, 0)
            for roots in [[backing, root], [root, backing]] {
                let report = scan(roots)
                XCTAssertEqual(report.progress.files, expected.files)
                XCTAssertEqual(report.progress.folders, expected.folders)
                XCTAssertEqual(report.progress.bytes, expected.bytes)
                XCTAssertEqual(report.progress.skipped, 0)
            }
            XCTAssertFalse(scan([backing, root]).largest.contains { $0.url == backing })
        }
    }

    func testBoundedRankingsAndCancellation() throws {
        try fixture { root in
            let count = DriveFolderScan.resultLimit + 3
            for i in (0..<count).reversed() {
                try fm.createDirectory(at: root.appendingPathComponent(String(format: "%04d", i)),
                                       withIntermediateDirectories: false)
            }
            let report = DriveFolderScan.run(roots: [root], cancelled: { false }, progress: { _ in })
            let expected = (0..<DriveFolderScan.resultLimit).map { String(format: "%04d", $0) }
            XCTAssertEqual(report.largest.map { $0.url.lastPathComponent }, expected)
            XCTAssertEqual(report.children.map { $0.url.lastPathComponent }, expected)
            var checks = 0, last: DriveFolderProgress?
            let partial = DriveFolderScan.run(roots: [root], cancelled: {
                checks += 1
                return checks > 12
            }, progress: { last = $0 })
            XCTAssertTrue(partial.cancelled)
            XCTAssertEqual(last?.folders, partial.progress.folders)
            XCTAssertLessThan(partial.progress.folders, report.progress.folders)
        }
    }
}
