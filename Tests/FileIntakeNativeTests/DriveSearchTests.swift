@testable import FileIntakeNativeCore
import Foundation
import XCTest

final class DriveSearchTests: XCTestCase {
    private func fixture(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    func testHiddenNamesAndSymlinkLoop() throws {
        try fixture { root in
            let folder = root.appendingPathComponent(".hidden")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let file = folder.appendingPathComponent(".Needle")
            try Data().write(to: file)
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("loop"), withDestinationURL: root)
            var last: DriveSearchProgress?
            DriveSearch.walk(roots: [root, root.appendingPathComponent("missing")], query: "needle", cancelled: { false }) { last = $0 }
            XCTAssertTrue(last?.visited == 3)
            XCTAssertTrue(last?.skipped == 1)
            XCTAssertTrue(last?.paths.map(\.path) == [file.path])
        }
    }

    func testStartupSearchOrder() {
        let startup = URL(fileURLWithPath: "/", isDirectory: true)
        let data = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)
        let external = URL(fileURLWithPath: "/Volumes/Fixture", isDirectory: true)
        XCTAssertEqual(DriveSearch.orderedRoots([startup, external, data]), [data, startup, external])
        XCTAssertEqual(DriveSearch.orderedRoots([external]), [external])
    }

    func testNestedAndRepeatedRootsMatchEachNameOnceInEitherOrder() throws {
        try fixture { root in
            let folder = root.appendingPathComponent("needle-folder", isDirectory: true)
            let nested = folder.appendingPathComponent("needle-nested", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            let file = nested.appendingPathComponent("needle-file")
            let hardLink = root.appendingPathComponent("needle-hardlink")
            let symlink = folder.appendingPathComponent("needle-symlink")
            try Data().write(to: file)
            try FileManager.default.linkItem(at: file, to: hardLink)
            try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: root)

            let expected = Set([folder, nested, file, hardLink, symlink].map(\.path))
            for roots in [[root, folder, nested, root], [nested, folder, folder, root]] {
                var last = DriveSearchProgress()
                DriveSearch.walk(roots: roots, query: "needle", cancelled: { false }) { last = $0 }
                XCTAssertEqual(last.visited, expected.count)
                XCTAssertEqual(last.matches, expected.count)
                XCTAssertEqual(last.paths.count, expected.count)
                XCTAssertEqual(Set(last.paths.map(\.path)), expected)
                XCTAssertEqual(last.skipped, 0)
                XCTAssertEqual(last.boundaries, 0)
            }
        }
    }

    func testFinderPathRequiresSameEntry() throws {
        try fixture { root in
            let backing = root.appendingPathComponent("Data", isDirectory: true)
            try FileManager.default.createDirectory(at: backing, withIntermediateDirectories: false)
            let original = backing.appendingPathComponent("report", isDirectory: false)
            let alias = root.appendingPathComponent("report", isDirectory: false)
            try Data().write(to: original)
            func resolved() -> URL { DriveSearch.finderPath(original, backing: backing, visible: root) }
            XCTAssertEqual(resolved(), original)
            try Data().write(to: alias)
            XCTAssertEqual(resolved(), original)
            try FileManager.default.removeItem(at: alias)
            try FileManager.default.linkItem(at: original, to: alias)
            XCTAssertEqual(resolved(), alias)
        }
    }

    func testBoundedResultsAndCancellation() throws {
        try fixture { root in
            let count = DriveSearch.resultLimit + 5
            for i in 0..<count { try Data().write(to: root.appendingPathComponent("item-\(i)")) }
            var last: DriveSearchProgress?
            DriveSearch.walk(roots: [root], query: "item", cancelled: { false }) { last = $0 }
            XCTAssertTrue(last?.paths.count == DriveSearch.resultLimit)
            XCTAssertTrue(last?.matches == count)
            var checks = 0
            DriveSearch.walk(roots: [root], query: "item", cancelled: {
                checks += 1
                return checks > 12
            }) { last = $0 }
            XCTAssertTrue((last?.visited ?? 0) > 0)
            XCTAssertTrue((last?.visited ?? count) < count)
        }
    }
}
