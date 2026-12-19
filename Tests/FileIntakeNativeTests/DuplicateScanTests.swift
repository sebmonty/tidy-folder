import Darwin
import Foundation
import XCTest
@testable import FileIntakeNativeCore

final class DuplicateScanTests: XCTestCase {
    private let fm = FileManager.default

    private func fixture(_ body: (URL) throws -> Void) throws {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try body(root.standardizedFileURL)
    }

    private func write(_ root: URL, _ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(repeating: 42, count: 8192).write(to: url)
        return url
    }

    private func assertReadOnly(_ record: FileRecord, tag: String) {
        XCTAssertNil(record.scanIdentity, record.path)
        XCTAssertNil(record.contentHash, record.path)
        XCTAssertNil(record.duplicateGroupID, record.path)
        XCTAssertNil(record.suggestedName, record.path)
        XCTAssertEqual(record.suggestedAction, .protect, record.path)
        XCTAssertEqual(record.valueLevel, .neverDelete, record.path)
        XCTAssertTrue(record.tags.contains(tag), record.path)
        XCTAssertTrue(record.reasons.first?.hasPrefix("Read-only:") == true, record.path)
    }

    func testSyncTrashAndModelStoresRemainVisibleButReadOnly() throws {
        try fixture { root in
            let scanner = FileScanner()
            let folders = [
                "Google Drive/My Drive": "synced", "GoogleDrive-work": "synced",
                "GoogleDriveFS": "synced", "iCloudDrive": "synced",
                "Library/CloudStorage/Provider": "synced", "Dropbox (Team)": "synced",
                "Library/Mobile Documents/com~apple~CloudDocs": "synced", "iCloud Drive": "synced",
                "OneDrive - Company": "synced", "onedrive-personal": "synced",
                ".Trash": "trash", ".Trashes/501": "trash", ".ollama": "modelStore",
                "relocated/manifests/example": "modelStore", "relocated/blobs": "modelStore",
                "models/blobs": "modelStore"
            ]
            var expected: [String: String] = [:]
            for (name, tag) in folders {
                let dir = root.appendingPathComponent(name, isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let file = try write(dir, "same")
                expected[file.path] = tag
            }
            let ordinary = try write(root, "local")
            let result = try scanner.scan(root: root,
                options: .init(includeSubfolders: true, includeHiddenFiles: true),
                protectedPaths: [], valuablePaths: [root.path], keptPaths: [root.path])
            XCTAssertEqual(result.records.count, folders.count + 1)
            XCTAssertEqual(result.summary.duplicateBytes, 0)
            XCTAssertTrue(result.duplicateGroups.isEmpty)
            for record in result.records {
                if record.path == ordinary.path {
                    XCTAssertNotNil(record.scanIdentity)
                    XCTAssertNil(record.contentHash, "managed files must not create a size bucket")
                    continue
                }
                let tag = try XCTUnwrap(expected[record.path])
                assertReadOnly(record, tag: tag)
                let file = URL(fileURLWithPath: record.path)
                assertReadOnly(try scanner.record(for: file), tag: tag)
                XCTAssertNil(try FileScanner.checkedHash(for: file, size: 8192))
            }
        }
    }

    func testCustomOllamaStoreAndFolderBoundaries() throws {
        try fixture { root in
            let store = root.appendingPathComponent("external models", isDirectory: true)
            let nested = store.appendingPathComponent("nested")
            try fm.createDirectory(at: nested, withIntermediateDirectories: true)
            let item = try write(nested, "model")
            let locations = LocalModelLocations(home: root, environment: ["OLLAMA_MODELS": store.path + "/"])
            let scanner = FileScanner(recordLimit: 100, modelLocations: locations)
            assertReadOnly(try scanner.record(for: item), tag: "modelStore")
            let result = try scanner.scanResult(root: nested, options: .init(findDuplicates: false))
            assertReadOnly(try XCTUnwrap(result.records.first), tag: "modelStore")
            for folder in ["external models-backup", "Dropboxper", "Trashcan", "documents/manifests"] {
                let dir = root.appendingPathComponent(folder)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let local = try write(dir, "Dropbox report.txt")
                let record = try scanner.record(for: local)
                XCTAssertNotNil(record.scanIdentity, folder)
                XCTAssertNotNil(record.contentHash, folder)
            }
        }
    }

    func testPlaceholderHasNoPreviewIdentity() throws {
        try fixture { root in
            let placeholder = try write(root, ".report.pdf.icloud")
            assertReadOnly(try FileScanner().record(for: placeholder), tag: "dataless")
            XCTAssertNil(try FileScanner.checkedHash(for: placeholder, size: 8192))
        }
    }

    func testHardlinksInsideAndOutsideScopeNeverEnterBuckets() throws {
        try fixture { root in
            let folder = root.appendingPathComponent("folder")
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            let linked = try write(folder, "linked")
            let other = try write(folder, "ordinary")
            try fm.linkItem(at: linked, to: root.appendingPathComponent("outside"))
            let scanner = FileScanner()
            for scope in [folder, root] {
                let result = try scanner.scanResult(root: scope, options: .init(includeSubfolders: true))
                XCTAssertTrue(result.duplicateGroups.isEmpty)
                XCTAssertEqual(result.summary.duplicateBytes, 0)
                XCTAssertTrue(result.records.allSatisfy { $0.contentHash == nil })
            }
            XCTAssertNil(try scanner.record(for: linked).contentHash)
            XCTAssertNil(try scanner.record(for: linked).scanIdentity)
            XCTAssertNotNil(try scanner.record(for: other, options: .init(findDuplicates: false)).scanIdentity)
            XCTAssertNil(try FileScanner.checkedHash(for: linked, size: 8192))
            XCTAssertNotNil(try scanner.record(for: other).contentHash)
            _ = try write(folder, "independent")
            let group = try XCTUnwrap(scanner.scanResult(root: folder).duplicateGroups.first)
            XCTAssertEqual(group.fileIDs.count, 2)
            XCTAssertFalse(group.fileIDs.contains(linked.path))
        }
    }

    func testDatalessFlagRejectsOtherwiseEligibleFile() {
        var info = stat()
        info.st_mode = mode_t(S_IFREG)
        info.st_nlink = 1
        XCTAssertTrue(FileScanner.hashableFile(info))
        info.st_flags |= UInt32(SF_DATALESS)
        XCTAssertFalse(FileScanner.hashableFile(info))
    }

    func testKeeperPrecedenceAndEligibleAllocationOnly() throws {
        try fixture { root in
            let folder = root.appendingPathComponent("private")
            let sibling = root.appendingPathComponent("private-more")
            for dir in [folder, sibling] { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
            let ordinary = try write(sibling, "ordinary")
            let valuable = try write(root, "valuable")
            let kept = try write(root, "kept")
            let protected = try write(folder, "protected")
            let result = try FileScanner().scan(
                root: root, options: .init(includeSubfolders: true), protectedPaths: [folder.path],
                valuablePaths: [valuable.path, protected.path], keptPaths: [kept.path]
            )
            let group = try XCTUnwrap(result.duplicateGroups.first)
            XCTAssertEqual(group.fileIDs.first, protected.path)
            XCTAssertEqual(group.fileIDs.count, 4)
            XCTAssertEqual(result.records.filter { $0.suggestedAction == .trash }.map(\.path), [ordinary.path])
            XCTAssertEqual(result.records.first { $0.path == protected.path }?.valueLevel, .neverDelete)
            XCTAssertEqual(result.records.first { $0.path == kept.path }?.suggestedAction, .keep)
            var info = stat()
            XCTAssertEqual(lstat(ordinary.path, &info), 0)
            let allocation = Int64(info.st_blocks) * 512
            XCTAssertEqual(group.reclaimableBytes, allocation)
            XCTAssertEqual(result.summary.duplicateBytes, allocation)
            let allProtected = try FileScanner().scan(root: root, options: .init(includeSubfolders: true),
                                                     protectedPaths: [root.path], valuablePaths: [])
            XCTAssertEqual(allProtected.summary.duplicateBytes, 0)
            XCTAssertEqual(allProtected.summary.neverDeleteFiles, 4)
        }
    }

    func testKeptOrValuableOutranksOlderOrdinaryCopy() throws {
        try fixture { root in
            _ = try write(root, "a")
            let newer = try write(root, "z")
            for keep in [true, false] {
                let result = try FileScanner().scan(root: root, protectedPaths: [],
                    valuablePaths: keep ? [] : [newer.path], keptPaths: keep ? [newer.path] : [])
                XCTAssertEqual(result.duplicateGroups.first?.fileIDs.first, newer.path)
                XCTAssertEqual(result.records.first { $0.path == newer.path }?.suggestedAction, .keep)
            }
        }
    }

    func testValuableAndKeptAncestorsRespectPathComponents() throws {
        try fixture { root in
            let parent = root.appendingPathComponent("saved")
            let nested = parent.appendingPathComponent("nested")
            let sibling = root.appendingPathComponent("saved-copy")
            for dir in [nested, sibling] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            let ordinary = try write(sibling, "a")
            let marked = try write(nested, "z")
            for keep in [true, false] {
                let paths: Set<String> = [parent.path.uppercased() + "/"]
                let result = try FileScanner().scan(root: root, options: .init(includeSubfolders: true),
                    protectedPaths: [], valuablePaths: keep ? [] : paths, keptPaths: keep ? paths : [])
                let keeper = try XCTUnwrap(result.records.first { $0.path == marked.path })
                XCTAssertEqual(result.duplicateGroups.first?.fileIDs.first, marked.path)
                XCTAssertEqual(keeper.suggestedAction, .keep)
                XCTAssertTrue(keeper.tags.contains(keep ? "kept" : "valuable"))
                let copy = try XCTUnwrap(result.records.first { $0.path == ordinary.path })
                XCTAssertEqual(copy.suggestedAction, .trash)
                XCTAssertEqual(result.summary.duplicateBytes, copy.allocatedBytes)
            }
        }
    }

    func testCodeAndSkillDirectoriesAreOpaqueEvenAsScanRoots() throws {
        try fixture { root in
            let scanner = FileScanner()
            let options = ScanOptions(includeSubfolders: true, includeHiddenFiles: true)
            for (folder, marker) in [("project", "Package.swift"), ("instructions", "SKILL.md"),
                                     ("skills", "example.txt")] {
                let dir = root.appendingPathComponent(folder, isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: false)
                _ = try write(dir, marker)
                _ = try write(dir, "inside")
                let result = try scanner.scanResult(root: dir, options: options)
                XCTAssertEqual(result.records.map(\.path), [dir.path])
                XCTAssertEqual(result.summary.totalBytes, 0)
                XCTAssertNil(try scanner.record(for: dir).scanIdentity)
            }
            let result = try scanner.scanResult(root: root, options: options)
            XCTAssertEqual(result.records.count, 3)
            XCTAssertTrue(result.records.allSatisfy {
                $0.suggestedAction == .protect && $0.valueLevel == .neverDelete &&
                    $0.sizeBytes == 0 && $0.scanIdentity == nil && $0.contentHash == nil
            })
        }
    }

    func testAccountRootWithManifestStillShowsItsProjectsAndDownloads() throws {
        try fixture { root in
            _ = try write(root, "package.json")
            for folder in ["node_modules", "Library", "Applications", "Project", "Downloads"] {
                let dir = root.appendingPathComponent(folder, isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                _ = try write(dir, folder == "Project" ? "Package.swift" : "sample.dmg")
            }
            let scanner = FileScanner(recordLimit: 100, home: root)
            let scan = try scanner.scanResult(root: root, options: .init(includeSubfolders: true))
            XCTAssertEqual(scan.records.count, 3)
            XCTAssertEqual(Set(scan.records.map(\.name)), ["package.json", "Project", "sample.dmg"])
            XCTAssertEqual(scan.records.first { $0.isProjectFolder }?.name, "Project")
            XCTAssertEqual(scan.records.filter(\.isSmallClutter).map(\.parentPath), [root.appendingPathComponent("Downloads").path])
        }
    }

    func testSparseCopyUsesItsOwnAllocationAndIdentity() throws {
        try fixture { root in
            let keeper = try write(root, "keeper")
            let sparse = try write(root, "sparse")
            let size: Int64 = 4 * 1024 * 1024
            for url in [keeper, sparse] {
                let handle = try FileHandle(forWritingTo: url)
                try handle.truncate(atOffset: UInt64(size))
                try handle.close()
            }
            let result = try FileScanner().scan(root: root, protectedPaths: [keeper.path], valuablePaths: [])
            let copy = try XCTUnwrap(result.records.first { $0.path == sparse.path })
            var info = stat()
            XCTAssertEqual(lstat(sparse.path, &info), 0)
            XCTAssertEqual(copy.scanIdentity, ScanIdentity(info))
            XCTAssertEqual(copy.allocatedBytes, Int64(info.st_blocks) * 512)
            XCTAssertEqual(result.summary.duplicateBytes, copy.allocatedBytes)
            XCTAssertEqual(result.duplicateGroups.first?.sizeBytesPerFile, size)
            let decoded = try JSONDecoder().decode(FileRecord.self, from: JSONEncoder().encode(copy))
            XCTAssertEqual(decoded.scanIdentity, copy.scanIdentity)
            XCTAssertEqual(decoded.allocatedBytes, copy.allocatedBytes)
            try Data(repeating: 0, count: Int(size)).write(to: sparse, options: .atomic)
            XCTAssertNil(try FileScanner.checkedHash(for: sparse, size: size, expected: copy.scanIdentity))
        }
    }

    func testCancellationLargeStreamingAndRecordLimit() throws {
        try fixture { root in
            let large = try write(root, "large")
            _ = try write(root, "small")
            let size: Int64 = 2 * 1024 * 1024 * 1024 + 1
            XCTAssertGreaterThanOrEqual(ScanOptions().maxHashBytes, size)
            let handle = try FileHandle(forWritingTo: large)
            try handle.truncate(atOffset: UInt64(size))
            try handle.close()
            var checks = 0
            XCTAssertThrowsError(try FileScanner.checkedHash(for: large, size: size, cancelled: {
                checks += 1
                return checks == 3
            })) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertEqual(checks, 3)
            XCTAssertThrowsError(try FileScanner().scan(root: root, protectedPaths: [], valuablePaths: [],
                                                        cancelled: { true })) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertThrowsError(try FileScanner(recordLimit: 1).scanResult(root: root)) { error in
                guard case FileScanError.scopeTooLarge(1) = error else { return XCTFail("\(error)") }
            }
        }
    }

    func testClassificationAndSizeUnits() throws {
        try fixture { root in
            for name in ["contract.swift", "invoice-skill.md", "receipt-source.zip"] {
                let url = try write(root, name)
                let item = FileClassifier.classify(url: url, isDirectory: false, sizeBytes: 1 << 30, screenshot: nil)
                XCTAssertEqual(item.valueLevel, .neverDelete)
                XCTAssertEqual(item.suggestedAction, .protect)
            }
            let paths = Set(["contract.swift", "invoice-skill.md"].map { root.appendingPathComponent($0).path })
            let result = try FileScanner().scan(root: root, protectedPaths: [], valuablePaths: paths, keptPaths: paths)
            XCTAssertTrue(result.records.allSatisfy { $0.suggestedAction == .protect })
            XCTAssertEqual(result.summary.duplicateBytes, 0)
            let bytes: Int64 = 1_073_741_824
            XCTAssertEqual(bytes.tidyHumanSize, ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
    }
}
