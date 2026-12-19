import Foundation
import Testing
@testable import FileIntakeNativeCore

struct SavedScanStoreTests {
    private func fixture(_ body: (URL, URL, SavedScan) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let scope = root.appendingPathComponent("scope", isDirectory: true)
        let child = scope.appendingPathComponent("child", isDirectory: true)
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = child.appendingPathComponent("sample")
        try Data("fixture".utf8).write(to: file)
        let report = DriveFolderScan.run(roots: [scope], cancelled: { false }, progress: { _ in })
        let end = Date(timeIntervalSinceReferenceDate: 12345.125)
        let scan = SavedScan(id: UUID(), scope: scope, started: end.addingTimeInterval(-5), finished: end, report: report)
        try body(root.appendingPathComponent("saved", isDirectory: true), file, scan)
        #expect(try Data(contentsOf: file) == Data("fixture".utf8))
    }

    @Test func roundTripOrderingAndRemoval() throws {
        try fixture { directory, _, scan in
            let store = SavedScanStore(directory: directory)
            #expect(try store.list().isEmpty)
            let newer = SavedScan(id: UUID(), scope: scan.info.scope, started: scan.info.finished,
                                  finished: scan.info.finished.addingTimeInterval(1), report: scan.report)
            try store.save(newer)
            try store.save(scan)
            try store.save(scan)
            let reopened = SavedScanStore(directory: directory)
            #expect(try reopened.list().map(\.id) == [newer.info.id, scan.info.id])
            let loaded = try reopened.load(scan.info.id)
            #expect(loaded.info.scope == scan.info.scope)
            #expect(loaded.info.finished == scan.info.finished)
            #expect(loaded.info.started == scan.info.started)
            #expect(loaded.info.files == 1)
            #expect(loaded.info.bytes == scan.report.progress.bytes)
            #expect(loaded.report.largest.map(\.url) == scan.report.largest.map(\.url))
            #expect(loaded.report.largestFiles.map(\.path) == scan.report.largestFiles.map(\.path))
            try reopened.remove(scan.info.id)
            #expect(try store.list().map(\.id) == [newer.info.id])
            #expect(throws: (any Error).self) { try store.load(scan.info.id) }
        }
    }

    @Test func limitsRankedResults() throws {
        try fixture { directory, _, scan in
            var report = scan.report
            let file = try #require(report.largestFiles.first)
            let folder = try #require(report.largest.first)
            report.olderFiles = Array(repeating: file, count: DriveFolderScan.fileResultLimit + 1)
            report.childrenByAge = Array(repeating: folder, count: DriveFolderScan.resultLimit + 1)
            let store = SavedScanStore(directory: directory)
            try store.save(SavedScan(id: scan.info.id, scope: scan.info.scope, started: scan.info.started,
                                     finished: scan.info.finished, report: report))
            let loaded = try store.load(scan.info.id)
            #expect(loaded.report.olderFiles.count == DriveFolderScan.fileResultLimit)
            #expect(loaded.report.childrenByAge.count == DriveFolderScan.resultLimit)
        }
    }

    @Test func ignoresDamageAndRefusesLinks() throws {
        try fixture { directory, file, scan in
            let fm = FileManager.default
            let store = SavedScanStore(directory: directory)
            try store.save(scan)
            let bad = UUID()
            let path = directory.appendingPathComponent(bad.uuidString + ".tidyscan")
            try Data("invalid".utf8).write(to: path)
            #expect(try store.list().map(\.id) == [scan.info.id])
            #expect(throws: (any Error).self) { try store.load(bad) }
            try fm.moveItem(at: path, to: directory.appendingPathComponent("unrelated"))
            try fm.createSymbolicLink(at: path, withDestinationURL: file)
            #expect(throws: (any Error).self) { try store.remove(bad) }
            #expect(try fm.destinationOfSymbolicLink(atPath: path.path) == file.path)
            let alias = directory.deletingLastPathComponent().appendingPathComponent("alias")
            try fm.createSymbolicLink(at: alias, withDestinationURL: directory)
            #expect(throws: (any Error).self) { try SavedScanStore(directory: alias).save(scan) }
        }
    }
}
