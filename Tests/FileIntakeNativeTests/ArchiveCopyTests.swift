import Darwin
import FileIntakeNativeCore
import Foundation
import Testing
@testable import FileIntakeNativeActions

struct ArchiveCopyTests {
    private struct Fixture {
        let root: URL
        let source: URL
        let destination: ArchiveCopyDestination
        let store: FileActionStore
        let record: FileRecord

        var target: URL { destination.folder.appendingPathComponent(record.name) }
        var service: ArchiveCopyService { ArchiveCopyService(store: store) }

        init(root: URL, bytes: Data) throws {
            self.root = root
            source = root.appendingPathComponent("sample.mov")
            let folder = root.appendingPathComponent("copies", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            destination = try ArchiveCopyDestination(folder: folder)
            store = try FileActionStore(supportDirectory: root.appendingPathComponent("support"))
            try bytes.write(to: source)
            var info = stat()
            guard lstat(source.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
            record = FileRecord(path: source.path, name: source.lastPathComponent, parentPath: root.path,
                sizeBytes: info.st_size, modifiedAt: Date(timeIntervalSince1970:
                    Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9),
                fileExtension: "mov", category: .video, sizeClass: .tiny, valueLevel: .likelyValuable,
                suggestedAction: .review, reasons: [],
                contentHash: bytes == Data("abc".utf8) ? "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" : nil,
                scanIdentity: ScanIdentity(info), allocatedBytes: Int64(info.st_blocks) * 512)
        }

        func contents() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: destination.folder.path)
        }
    }

    private func fixture(bytes: Data = Data("abc".utf8), _ body: (Fixture) throws -> Void) throws {
        // Foundation may spell /private/var as /var, which O_NOFOLLOW_ANY rejects.
        let temp = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temp) }
        let root = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(Fixture(root: root, bytes: bytes))
    }

    @Test func verifiesBytesWithoutTouchingSourceOrOverwriting() throws {
        try fixture { f in
            let url = try f.service.copy(f.record, to: f.destination)
            #expect(url.path == f.target.path)
            #expect(try Data(contentsOf: url) == Data("abc".utf8))
            #expect(try Data(contentsOf: f.source) == Data("abc".utf8))
            #expect(ArchiveCopyService.isLocal(f.record))
            #expect(throws: (any Error).self) { try f.service.copy(f.record, to: f.destination) }
            #expect(try f.contents() == [f.record.name])
        }
    }

    @Test func concurrentCollisionIsNeverReplaced() throws {
        try fixture { (f: Fixture) throws -> Void in
            #expect(throws: (any Error).self) {
                try f.service.copy(f.record, to: f.destination) { fraction in
                    if fraction == 1 { try? Data("existing".utf8).write(to: f.target) }
                }
            }
            #expect(try Data(contentsOf: f.target) == Data("existing".utf8))
            #expect(try f.contents() == [f.record.name])
        }
    }

    @Test func corruptStageAndWrongScanHashNeverPublish() throws {
        try fixture { (f: Fixture) throws -> Void in
            var wrong = f.record
            wrong.contentHash = String(repeating: "0", count: 64)
            #expect(throws: (any Error).self) { try f.service.copy(wrong, to: f.destination) }
            #expect(throws: (any Error).self) {
                try f.service.copy(f.record, to: f.destination) { fraction in
                    if fraction == 0.5, let stage = try? f.contents().first {
                        try? Data("xyz".utf8).write(to: f.destination.folder.appendingPathComponent(stage))
                    }
                }
            }
            #expect(try f.contents().isEmpty)
            #expect(try Data(contentsOf: f.source) == Data("abc".utf8))
        }
    }

    @Test func cancellationCleansOnlyStagingFile() async throws {
        try await Task.detached {
            try fixture { (f: Fixture) throws -> Void in
                #expect(throws: CancellationError.self) {
                    try f.service.copy(f.record, to: f.destination) { _ in
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
                #expect(try f.contents().isEmpty)
                #expect(try Data(contentsOf: f.source) == Data("abc".utf8))
            }
        }.value
    }

    @Test func rechecksProtectionBeforePublish() throws {
        try fixture { (f: Fixture) throws -> Void in
            #expect(throws: (any Error).self) {
                try f.service.copy(f.record, to: f.destination) { fraction in
                    if fraction == 0.5 { _ = try? f.store.markNeverDelete(path: f.source.path) }
                }
            }
            #expect(try f.store.loadProtectionState().neverDeletePaths.contains(f.record.path))
            #expect(try f.contents().isEmpty)
        }
    }

    @Test func keepValuableAndProtectedAncestorsRejectStaleSelections() throws {
        for mode in ["keep", "valuable", "parent"] {
            try fixture { f in
                switch mode {
                case "keep": try FileActionService(store: f.store).keep(record: f.record)
                case "valuable": _ = try f.store.markValuable(record: f.record)
                default: _ = try f.store.markNeverDelete(path: f.root.path)
                }
                #expect(throws: (any Error).self) { try f.service.copy(f.record, to: f.destination) }
                #expect(try f.contents().isEmpty)
            }
        }
    }

    @Test func replacingSourceDuringStreamingRejectsUnhashedCopy() throws {
        let bytes = Data(repeating: 42, count: 2_097_152)
        try fixture(bytes: bytes) { (f: Fixture) throws -> Void in
            var replaced = false
            #expect(throws: (any Error).self) {
                try f.service.copy(f.record, to: f.destination) { fraction in
                    if !replaced, fraction < 0.5 {
                        do {
                            try bytes.write(to: f.source, options: .atomic)
                            replaced = true
                        } catch { Issue.record(error) }
                    }
                }
            }
            #expect(replaced)
            #expect(try f.contents().isEmpty)
            #expect(try Data(contentsOf: f.source) == bytes)
        }
    }

    @Test func staleFileLinksAndReplacedDirectoryFailClosed() throws {
        try fixture { f in
            let fm = FileManager.default
            try Data("abc".utf8).write(to: f.source, options: .atomic)
            #expect(throws: (any Error).self) { try f.service.copy(f.record, to: f.destination) }
            try fm.removeItem(at: f.source)
            try fm.createSymbolicLink(at: f.source, withDestinationURL: f.root)
            #expect(!ArchiveCopyService.isLocal(f.record))
            #expect(throws: (any Error).self) { try ArchiveCopyDestination(folder: f.source) }
            #expect(try f.contents().isEmpty)
        }
        try fixture { f in
            try FileManager.default.moveItem(at: f.destination.folder, to: f.root.appendingPathComponent("old"))
            try FileManager.default.createDirectory(at: f.destination.folder, withIntermediateDirectories: false)
            #expect(throws: (any Error).self) { try f.service.copy(f.record, to: f.destination) }
            #expect(try f.contents().isEmpty)
        }
    }

    @Test func filtersCloudSensitiveProtectedAndUnidentifiedFiles() throws {
        try fixture { f in
            for path in ["/Library/CloudStorage/GoogleDrive-a/a.mov", "/Dropbox/a.mov", "/iCloud Drive/a.mov",
                         "/OneDrive - Work/a.mov", "/a.icloud", "/.ssh/id_rsa", "/wallet.dat", "/tax return.pdf"] {
                var item = f.record
                item.path = path
                item.name = (path as NSString).lastPathComponent
                #expect(!ArchiveCopyPolicy.permits(item))
            }
            var item = f.record
            item.valueLevel = .neverDelete
            #expect(!ArchiveCopyPolicy.permits(item))
            item = f.record
            item.allocatedBytes = 0
            #expect(!ArchiveCopyPolicy.permits(item))
            item = f.record
            item.scanIdentity = nil
            #expect(!ArchiveCopyPolicy.permits(item))
        }
    }

    @Test func sizeOrModificationAgeIncludesThresholds() throws {
        try fixture { f in
            var item = f.record
            let now = item.modifiedAt
            #expect(!ArchiveCopyPolicy.matches(item, minimumMiB: 1, minimumDays: 30, now: now))
            item.sizeBytes = 1_048_576
            #expect(ArchiveCopyPolicy.matches(item, minimumMiB: 1, minimumDays: 30, now: now))
            item.sizeBytes = 3
            item.modifiedAt = now.addingTimeInterval(-30 * 86_400)
            #expect(ArchiveCopyPolicy.matches(item, minimumMiB: 1, minimumDays: 30, now: now))
            #expect(ArchiveCopyPolicy.matches(item, minimumMiB: 0, minimumDays: 0, now: now))
        }
    }
}
