@testable import FileIntakeNativeCore
import Darwin
import Foundation
import XCTest

final class ScanExportInventoryTests: XCTestCase {
    private let fm = FileManager.default
    private func fixture(_ body: (URL, URL) throws -> Void) throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        try body(dir, dir.appendingPathComponent("inventory # ? % report.jsonl", isDirectory: false))
    }

    private func entry(_ path: String) -> ScanInventoryEntry {
        ScanInventoryEntry(kind: "file", path: path, allocatedBytes: 0, modified: Date(timeIntervalSince1970: 42),
                           accessed: nil, note: "literal\tquote: \"")
    }

    func testBufferedJSONLinesPrivatePermissionsAndAtomicVisibility() throws {
        try fixture { _, output in
            let writer = try ScanInventoryWriter(destination: output)
            let staging = writer.exclusionURLs[1]
            XCTAssertEqual(writer.exclusionURLs.first, output)
            XCTAssertEqual(writer.excludedPaths, Set(writer.exclusionURLs.map(\.path)))
            let path = "/Users/example/\u{00e9}/a\r\n\"\\b#?%.txt"
            for i in 0..<4_000 { try writer.append(entry("\(i):\(path)")) }
            var info = stat()
            XCTAssertEqual(lstat(staging.path, &info), 0)
            XCTAssertEqual(info.st_mode & 0o777, 0o600)
            XCTAssertGreaterThan(info.st_size, 0, "Large scans must stream to disk before finish")
            XCTAssertFalse(fm.fileExists(atPath: output.path))
            try writer.finish()
            XCTAssertFalse(fm.fileExists(atPath: staging.path))
            XCTAssertThrowsError(try writer.append(entry("late")))
            XCTAssertThrowsError(try writer.finish())
            writer.abort()
            let data = try Data(contentsOf: output)
            XCTAssertEqual(data.last, 10)
            let lines = data.split(separator: 10)
            XCTAssertEqual(lines.count, 4_000)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            for (i, line) in lines.enumerated() {
                let decoded = try decoder.decode(ScanInventoryEntry.self, from: Data(line))
                XCTAssertEqual(decoded.path, "\(i):\(path)")
                XCTAssertEqual(decoded.modified, Date(timeIntervalSince1970: 42))
                XCTAssertEqual(decoded.allocatedBytes, 0)
                XCTAssertNil(decoded.accessed)
                XCTAssertEqual(decoded.note, "literal\tquote: \"")
            }
        }
    }

    func testExistingFileAndDanglingDestinationSymlinkAreUntouched() throws {
        try fixture { dir, output in
            let original = Data("keep this".utf8)
            try original.write(to: output)
            XCTAssertThrowsError(try ScanInventoryWriter(destination: output))
            XCTAssertEqual(try Data(contentsOf: output), original)
            try fm.removeItem(at: output)
            let missing = dir.appendingPathComponent("absent")
            try fm.createSymbolicLink(at: output, withDestinationURL: missing)
            XCTAssertThrowsError(try ScanInventoryWriter(destination: output))
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: output.path), missing.path)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).count, 1)
        }
    }

    func testWalkerExcludesInventoryEvenThroughAlternateParentSpelling() throws {
        try fixture { dir, _ in
            let root = dir.appendingPathComponent("scanned", isDirectory: true)
            let alias = dir.appendingPathComponent("alias", isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            try fm.createSymbolicLink(at: alias, withDestinationURL: root)
            let userFile = root.appendingPathComponent("keep.txt")
            try Data(repeating: 1, count: 8192).write(to: userFile)
            let output = alias.appendingPathComponent("complete.jsonl", isDirectory: false)
            let writer = try ScanInventoryWriter(destination: output)
            var failure: Error?
            let report = DriveFolderScan.run(roots: [root], excludedPaths: Set(writer.exclusionURLs.map(\.path)),
                                             inventory: { event in
                do { try writer.append(event) } catch { failure = error }
            }, cancelled: { failure != nil }, progress: { _ in })
            if let failure { throw failure }
            XCTAssertFalse(report.cancelled)
            XCTAssertEqual(report.progress.files, 1)
            try writer.finish()
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let rows = try Data(contentsOf: output).split(separator: 10).map {
                try decoder.decode(ScanInventoryEntry.self, from: Data($0))
            }
            XCTAssertEqual(rows.map(\.kind), ["file", "folder"])
            XCTAssertEqual(rows.map(\.path), [userFile.path, root.path])
        }
    }

    func testFileCreatedDuringScanWinsOnFinishAndCancel() throws {
        try fixture { dir, output in
            for publish in [true, false] {
                let writer = try ScanInventoryWriter(destination: output)
                try writer.append(entry("/example"))
                let original = Data("belongs to another writer".utf8)
                try original.write(to: output)
                if publish { XCTAssertThrowsError(try writer.finish()) }
                writer.abort()
                writer.abort()
                XCTAssertEqual(try Data(contentsOf: output), original)
                XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).count, 1)
                try fm.removeItem(at: output)
            }
        }
    }

    func testReplacedStagingNameIsNeitherPublishedNorRemoved() throws {
        try fixture { dir, output in
            for publish in [true, false] {
                let writer = try ScanInventoryWriter(destination: output)
                let staging = writer.exclusionURLs[1]
                try fm.removeItem(at: staging)
                let original = Data("unrelated replacement".utf8)
                try original.write(to: staging)
                if publish { XCTAssertThrowsError(try writer.finish()) }
                writer.abort()
                XCTAssertEqual(try Data(contentsOf: staging), original)
                XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).count, 1)
                try fm.removeItem(at: staging)
            }
        }
    }

    func testEmptyInventoryCanFinishAndAbandonedWriterCleansUp() throws {
        try fixture { dir, output in
            do {
                let writer = try ScanInventoryWriter(destination: output)
                try writer.append(entry("abandoned"))
            }
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)
            try ScanInventoryWriter(destination: output).finish()
            XCTAssertEqual(try Data(contentsOf: output).count, 0)
        }
    }

    func testLowSpaceAtOpenDuringStreamingAndBeforePublication() throws {
        try fixture { dir, output in
            XCTAssertThrowsError(try ScanInventoryWriter(destination: output, availableBytes: { _ in (1 << 30) - 1 }))
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)
            let writer = try ScanInventoryWriter(destination: output) { fd in
                var info = stat()
                guard fstat(fd, &info) == 0 else { throw POSIXError(.EBADF) }
                return info.st_size < (16 << 20) ? 2 << 30 : 0
            }
            let large = entry(String(repeating: "x", count: 1 << 20))
            XCTAssertThrowsError(try (0..<17).forEach { _ in try writer.append(large) })
            XCTAssertThrowsError(try writer.append(entry("must not grow")))
            XCTAssertThrowsError(try writer.finish())
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)

            // Even the final short write may spend only the space above the reserve.
            let tight = try ScanInventoryWriter(destination: output) { fd in
                var info = stat()
                guard fstat(fd, &info) == 0 else { throw POSIXError(.EBADF) }
                return (1 << 30) + UInt64(max(0, 32 - info.st_size))
            }
            try tight.append(entry("buffered"))
            XCTAssertThrowsError(try tight.finish())
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)
        }
    }
}
