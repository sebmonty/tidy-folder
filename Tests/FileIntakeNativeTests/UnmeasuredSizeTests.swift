import FileIntakeNativeCore
import Foundation
import Testing

struct UnmeasuredSizeTests {
    @Test func protectedFoldersAreNotEmptyFiles() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }

        for (name, marker) in [("Project", "Package.swift"), ("Instructions", "SKILL.md")] {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("fixture".utf8).write(to: folder.appendingPathComponent(marker))
        }
        try Data().write(to: root.appendingPathComponent("empty.txt"))
        let result = try FileScanner().scanResult(root: root, options: ScanOptions(includeSubfolders: true))
        #expect(result.records.count == 3)
        for name in ["Project", "Instructions"] {
            let folder = try #require(result.records.first { $0.name == name })
            #expect(folder.sizeClass == .notMeasured)
            #expect(folder.sizeLabel == "Not measured")
            #expect(folder.valueLevel == .neverDelete)
            #expect(folder.suggestedAction == .protect)
            #expect(folder.scanIdentity == nil)
        }
        let empty = try #require(result.records.first { $0.name == "empty.txt" })
        #expect(empty.sizeClass == .tiny)
        #expect(empty.sizeLabel == Int64(0).tidyHumanSize)
    }
}
