import Foundation
import Testing
@testable import FileIntakeNativeCore

struct FolderExplorationTests {
    private func fixture(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    private func put(_ root: URL, _ path: String, _ size: Int, old: Bool = false) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: size).write(to: url)
        if old {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -200 * 86400)],
                                                  ofItemAtPath: url.path)
        }
    }

    private func scan(_ root: URL, protected: Set<String> = []) -> DriveFolderReport {
        DriveFolderScan.measure(roots: [root], protectedPaths: protected, cancelled: { false }, progress: { _ in },
                                asOf: Date(), locationRoot: { _ in "/users/example/documents/sample projects" })
    }

    @Test func renderFramesCountLinksOnceAndBreakDownVersions() throws {
        try fixture { root in
            try put(root, "Movie/review/v1/shots/frame_0001.PNG", 8192)
            try put(root, "Movie/review/v2/frames/0002.png", 16384)
            try FileManager.default.linkItem(at: root.appendingPathComponent("Movie/review/v1/shots/frame_0001.PNG"),
                                             to: root.appendingPathComponent("Movie/review/v2/frame_0001.png"))
            try put(root, "Movie/review/v1/short_001.png", 128)
            try put(root, "Movie/review/final.mp4", 1024)
            try put(root, "Movie/originals/frame_0001.png", 4096)
            let report = scan(root)
            #expect(report.progress.logicalBytes == 29824)
            #expect(report.frames.count == 2)
            #expect(report.frames.hardLinkedBytes > 0)
            #expect(report.frames.bytes > report.frames.hardLinkedBytes)
            #expect(report.renderFolders.map(\.url.lastPathComponent) == ["review"])
            #expect(report.renderFolders.first?.frames.bytes == report.frames.bytes)
            let nested = DriveFolderScan.measure(roots: [root.appendingPathComponent("Movie/review")],
                cancelled: { false }, progress: { _ in }, asOf: Date(), locationRoot: { _ in "/users/test/documents/movie/review" })
            #expect(nested.renderFolders.reduce(Int64(0)) { $0 + $1.frames.bytes } == report.frames.bytes)
            #expect(nested.renderFolders.allSatisfy { ["v1", "v2"].contains($0.url.lastPathComponent) })
            let data = try ScanSummaryExport.data(report: report, scope: root)
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect((json["frames"] as? [String: Int64])?["bytes"] == report.frames.bytes)
            #expect((json["renderFolders"] as? [[String: Any]])?.count == 1)
        }
    }

    @Test func renderDetectionExcludesProtectedAndSensitivePaths() throws {
        try fixture { root in
            try put(root, "Renders/shot00001.png", 8192)
            try put(root, "backup/review/shot00001.png", 8192)
            try put(root, "frames/.git/shot00001.png", 8192)
            try put(root, "review/shot0001.png.jpg", 8192)
            #expect(scan(root).frames.count == 1)
            let blocked = scan(root, protected: ["/users/example/documents/sample projects/renders/shot00001.png"])
            #expect(blocked.frames.count == 0)
            #expect(blocked.renderFolders.isEmpty)
            #expect(blocked.progress.files == 4)
        }
    }

    @Test func identicalFramesAreNotBulkDuplicates() throws {
        try fixture { root in
            try put(root, "review/v1/frame0001.PNG", 8192)
            try put(root, "review/v1/frame0002.png", 8192)
            let result = try FileScanner().scanResult(root: root.appendingPathComponent("review/v1"),
                                                      options: ScanOptions(includeSubfolders: true, findDuplicates: true))
            #expect(result.records.count == 2)
            #expect(result.records.allSatisfy { $0.scanIdentity == nil && $0.suggestedAction == .protect })
            #expect(result.duplicateGroups.isEmpty)
        }
    }

    @Test func collapseOnlyNearSingleChildParents() throws {
        try fixture { root in
            try put(root, "Users/example/Documents/work", 1_048_576)
            try put(root, "Users/example/Downloads/new", 256_000)
            try put(root, "Users/Other/small", 1)
            let report = scan(root)
            #expect(report.largest.contains { $0.url.lastPathComponent == "Users" })
            let names = report.focusedLargest.map { $0.url.lastPathComponent }
            #expect(!names.contains("Users"))
            #expect(names.contains("example") && names.contains("Documents") && names.contains("Downloads"))
        }
    }

    @Test func olderRankingsAreIndependentOfLargestLimits() throws {
        try fixture { root in
            for i in 0...DriveFolderScan.resultLimit { try put(root, "active-\(i)/big", 32_768) }
            try put(root, "quiet/old", 4096, old: true)
            try put(root, "direct", 2048, old: true)
            let report = scan(root)
            #expect(!report.children.contains { $0.url.lastPathComponent == "quiet" })
            #expect(report.childrenByAge.first?.url.lastPathComponent == "quiet")
            #expect(report.olderFiles.count == 2)
            #expect(!report.largestFiles.contains { $0.path.hasSuffix("/old") })
            #expect(report.olderFiles.contains { $0.path.hasSuffix("/direct") })
        }
    }

    @Test func reviewBytesAreScopedAndProtectedSubtreesAreExcluded() throws {
        try fixture { root in
            try put(root, "editor/package.json", 100)
            try put(root, "editor/node_modules/pkg/bundle.js", 65_536, old: true)
            try put(root, "editor/source.js", 4096)
            let report = scan(root)
            let editor = try #require(report.children.first)
            #expect(editor.hasProjectMarker)
            #expect(editor.rebuildReviewBytes > 0)
            #expect(editor.olderBytes == editor.rebuildReviewBytes)
            #expect(editor.bytes > editor.rebuildReviewBytes)
            let blocked = scan(root, protected: ["/users/example/documents/sample projects/editor/node_modules"])
            #expect(blocked.children.first?.rebuildReviewBytes == 0)
        }
    }
}
