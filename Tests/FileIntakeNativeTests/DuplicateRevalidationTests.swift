import Foundation
import Darwin
import Testing
import FileIntakeNativeActions

struct DuplicateRevalidationTests {
    let abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    private func fixtures(_ body: (URL, URL) throws -> Void) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let keeper = dir.appendingPathComponent("keeper")
        let copy = dir.appendingPathComponent("copy")
        for url in [keeper, copy] { try Data("abc".utf8).write(to: url) }
        try body(keeper, copy)
    }

    @Test func verifiedPairRejectsReplacementAndChangedContents() throws {
        try fixtures { k, c in
            let pair = try DuplicateRevalidation(keeper: k.path, copy: c.path, expectedHash: abc)
            try pair.checkPaths()
            try Data("abc".utf8).write(to: k, options: .atomic)
            #expect(throws: (any Error).self) { try pair.checkPaths() }
            for url in [k, c] { try Data("def".utf8).write(to: url) }
            #expect(throws: (any Error).self) {
                try DuplicateRevalidation(keeper: k.path, copy: c.path, expectedHash: abc)
            }
        }
    }

    @Test func rejectsMissingKeeperAndAliases() throws {
        try fixtures { k, c in
            func verify() throws { _ = try DuplicateRevalidation(keeper: k.path, copy: c.path, expectedHash: abc) }
            let fm = FileManager.default
            try fm.removeItem(at: k)
            #expect(throws: (any Error).self) { try verify() }
            try fm.createSymbolicLink(at: k, withDestinationURL: c)
            #expect(throws: (any Error).self) { try verify() }
            try fm.removeItem(at: k)
            try fm.linkItem(at: c, to: k)
            #expect(throws: (any Error).self) { try verify() }
        }
    }

    @Test func rejectsChangedCopyWithUntouchedKeeper() throws {
        try fixtures { k, c in
            try Data("abd".utf8).write(to: c)
            #expect(throws: (any Error).self) {
                try DuplicateRevalidation(keeper: k.path, copy: c.path, expectedHash: abc)
            }
        }
    }

    @Test func comparesAttributeNamesAndRawBytes() throws {
        try fixtures { k, c in
            let name = "com.example.duplicate-fixture"
            func set(_ url: URL, _ bytes: [UInt8]) throws {
                let result = bytes.withUnsafeBytes {
                    setxattr(url.path, name, $0.baseAddress, $0.count, 0, 0)
                }
                try #require(result == 0)
            }
            func verify() throws {
                _ = try DuplicateRevalidation(keeper: k.path, copy: c.path, expectedHash: abc)
            }
            try set(k, [0, 255])
            #expect(throws: (any Error).self) { try verify() }
            try set(c, [0, 255])
            try verify()
            try set(c, [0, 254])
            #expect(throws: (any Error).self) { try verify() }
        }
    }
}
