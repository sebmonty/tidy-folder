import Darwin
import Foundation
import XCTest
@testable import FileIntakeNativeCore

final class ScannerHashTests: XCTestCase {
    private func fixture(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    func testCandidatesSpanRootsButRequireEqualContent() throws {
        try fixture { root in
            let a = root.appendingPathComponent("a")
            let b = root.appendingPathComponent("b")
            for dir in [a, b] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false) }
            for (dir, name, contents) in [(a,"one","ab"), (b,"two","ab"), (b,"other","cd"),
                                          (a,"alone","x"), (a,"large","abcd"), (b,"large2","abcd")] {
                try Data(contents.utf8).write(to: dir.appendingPathComponent(name))
            }
            let scanner = FileScanner()
            let options = ScanOptions(maxHashBytes: 2)
            let records = try scanner.scan(roots: [a, b], options: options)
            XCTAssertEqual(Set(records.filter { $0.contentHash != nil }.map(\.name)), ["one","two","other"])
            XCTAssertEqual(Set(records.filter { $0.duplicateGroupID != nil }.map(\.name)), ["one","two"])
            XCTAssertTrue(try scanner.scan(root: a, options: options).allSatisfy { $0.contentHash == nil })
            XCTAssertNotNil(try scanner.record(for: a.appendingPathComponent("alone")).contentHash)
            XCTAssertTrue(try scanner.scan(roots: [a,b], options: .init(findDuplicates: false))
                .allSatisfy { $0.contentHash == nil })
        }
    }

    func testOverlappingRootsEmitEachRecordOnce() throws {
        try fixture { root in
            let nested = root.appendingPathComponent("nested")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
            let first = nested.appendingPathComponent("first")
            let second = root.appendingPathComponent("second")
            let unique = nested.appendingPathComponent("unique")
            for file in [first, second] { try Data("same".utf8).write(to: file) }
            try Data("unique".utf8).write(to: unique)

            let records = try FileScanner().scan(roots: [nested, root, nested, first],
                                                 options: .init(includeSubfolders: true))
            XCTAssertEqual(records.count, 3, records.map(\.path).joined(separator: "\n"))
            XCTAssertEqual(Set(records.map(\.id)).count, 3)
            let duplicates = records.filter { $0.duplicateGroupID != nil }
            XCTAssertEqual(Set(duplicates.map(\.name)), ["first", "second"])
            XCTAssertEqual(Set(duplicates.compactMap(\.duplicateGroupID)).count, 1)
            XCTAssertNil(try XCTUnwrap(records.first { $0.name == "unique" }).contentHash)
        }
    }

    func testCandidateReplacedBetweenInventoryAndOpen() throws {
        try fixture { root in
            let path = root.appendingPathComponent("candidate")
            let target = root.appendingPathComponent("target")
            try Data().write(to: path)
            try Data().write(to: target)
            let size = try FileScanner().record(for: path).sizeBytes
            try FileManager.default.removeItem(at: path)
            XCTAssertEqual(mkfifo(path.path, 0o600), 0)
            XCTAssertNil(try FileScanner.checkedHash(for: path, size: size))
            try FileManager.default.removeItem(at: path)
            try FileManager.default.createSymbolicLink(at: path, withDestinationURL: target)
            XCTAssertNil(try FileScanner.checkedHash(for: path, size: size))
            XCTAssertNil(try FileScanner().record(for: path).contentHash)
        }
    }
}
