import Darwin
@testable import FileIntakeNativeCore
import XCTest

final class LocalModelScannerTests: XCTestCase {
    private let fm = FileManager.default
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)
    private let c = String(repeating: "c", count: 64)

    private func fixture(_ body: (URL) throws -> Void) throws {
        // Foundation can shorten /private/var to the /var symlink even after resolving.
        let path = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(path) }
        let root = URL(fileURLWithPath: String(cString: path), isDirectory: true).appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try body(root)
    }

    @discardableResult
    private func write(_ data: Data, _ url: URL, access: Int? = nil) throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        if let access {
            let times = [timeval(tv_sec: access, tv_usec: 0), timeval(tv_sec: 1_500_000_000, tv_usec: 0)]
            XCTAssertEqual(utimes(url.path, times), 0)
        }
        return url
    }

    private func tag(_ name: String, in root: URL, layers: [String], config: String? = nil) throws {
        var json: [String: Any] = ["layers": layers.map { ["digest": "sha256:" + $0, "size": 999] }]
        if let config { json["config"] = ["digest": "sha256:" + config] }
        try write(JSONSerialization.data(withJSONObject: json),
                  root.appending(path: "manifests/registry.ollama.ai/library/sample/" + name))
    }

    func testLocationsDoNotRequireExistingStores() throws {
        try fixture { home in
            let custom = home.appending(path: "my models")
            let locations = LocalModelLocations(home: home, environment: ["OLLAMA_MODELS": custom.path])
            XCTAssertEqual(locations.defaultStore.path, home.path + "/.ollama/models")
            XCTAssertEqual(locations.environmentStore?.path, custom.path)
            for path in ["", "relative", locations.defaultStore.path] {
                XCTAssertNil(LocalModelLocations(home: home, environment: ["OLLAMA_MODELS": path]).environmentStore)
            }
        }
    }

    func testSharedLayersAndConfigUseDiskMetadataAndLatestAccessNotManifestDates() throws {
        try fixture { root in
            let store = root.appending(path: ".ollama/models")
            try write(Data(count: 100), store.appending(path: "blobs/sha256-" + a), access: 1_600_000_000)
            try write(Data(count: 30), store.appending(path: "blobs/sha256-" + b), access: 1_700_000_000)
            try write(Data(count: 5), store.appending(path: "blobs/sha256-" + c), access: 1_550_000_000)
            try write(Data(count: 22), store.appending(path: "blobs/unreferenced"))
            try tag("large", in: store, layers: [a, a, b], config: c)
            try tag("small", in: store, layers: [a], config: c)
            let result = try LocalModelScanner.scan(root: root)
            XCTAssertEqual(result.skipped, 0)
            XCTAssertEqual(result.models.map(\.name), ["sample:large", "sample:small"])
            XCTAssertEqual(result.totalBytes, 135)
            XCTAssertEqual(result.sharedBytes, 105)
            XCTAssertEqual(result.models.map(\.bytes), [135, 105])
            XCTAssertEqual(result.models.map(\.sharedBytes), [105, 105])
            XCTAssertEqual(result.models.map { $0.recordedAccess?.timeIntervalSince1970 }, [1_700_000_000, 1_600_000_000])
        }
    }

    func testGGUFHardLinksAndAgeBoundaries() throws {
        try fixture { root in
            let file = try write(Data(count: 14), root.appending(path: "sub/large.GgUf"), access: 1_700_000_000)
            try fm.linkItem(at: file, to: root.appending(path: "alias.gguf"))
            try write(Data(count: 8), root.appending(path: "incomplete.gguf.part"))
            try write(Data(count: 7), root.appending(path: "future.gguf"), access: 2_100_000_000)
            try write(Data(count: 2), root.appending(path: "zero.gguf"), access: 0)
            let result = try LocalModelScanner.scan(root: root)
            XCTAssertEqual(result.totalBytes, 23)
            XCTAssertEqual(result.sharedBytes, 14)
            XCTAssertEqual(result.models.map(\.bytes), [14, 14, 7, 2])
            let item = try XCTUnwrap(result.models.first)
            let cutoff = Date(timeIntervalSince1970: 1_700_000_000 + 90 * 86_400)
            XCTAssertEqual(item.daysSinceAccess(at: cutoff), 90)
            XCTAssertEqual(item.daysSinceAccess(at: cutoff.addingTimeInterval(-1)), 89)
            XCTAssertTrue(result.models.suffix(2).allSatisfy { $0.daysSinceAccess(at: cutoff) == nil })
        }
    }

    func testSymlinksTraversalOversizedAndMalformedTags() throws {
        try fixture { root in
            let store = root.appending(path: "store")
            let external = try write(Data(count: 99), root.appending(path: "elsewhere/outside.gguf"))
            try write(Data(count: 5), store.appending(path: "blobs/sha256-" + a))
            try fm.createSymbolicLink(at: store.appending(path: "blobs/sha256-" + b), withDestinationURL: external)
            try fm.createSymbolicLink(at: store.appending(path: "linked.gguf"), withDestinationURL: external)
            try fm.createSymbolicLink(at: store.appending(path: "loop"), withDestinationURL: root)
            try tag("partial", in: store, layers: [a, b, c, "../elsewhere/outside.gguf"])
            let tags = store.appending(path: "manifests/registry.ollama.ai/library/sample")
            try write(Data("not JSON".utf8), tags.appending(path: "bad"))
            try write(Data(repeating: 32, count: 512 * 1024 + 1), tags.appending(path: "huge"))
            try fm.createSymbolicLink(at: tags.appending(path: "link"), withDestinationURL: tags.appending(path: "partial"))
            let result = try LocalModelScanner.scan(root: store)
            XCTAssertEqual(result.models.map(\.name), ["sample:partial"])
            XCTAssertEqual(result.models.first?.missingFiles, 3)
            XCTAssertNil(result.models.first?.recordedAccess)
            XCTAssertEqual(result.totalBytes, 5)
            XCTAssertGreaterThanOrEqual(result.skipped, 5)
            XCTAssertThrowsError(try LocalModelScanner.scan(root: store.appending(path: "loop")))
            XCTAssertThrowsError(try LocalModelScanner.scan(root: store.appending(path: "loop/elsewhere")))
        }
    }

    func testSeparateCopiesAreNotSharedAndSparseGGUFUsesLogicalSize() throws {
        try fixture { root in
            for folder in ["first", "second"] {
                let store = root.appending(path: folder)
                try write(Data(count: 33), store.appending(path: "blobs/sha256-" + a))
                try tag("latest", in: store, layers: [a])
            }
            let sparse = try write(Data(), root.appending(path: "sparse.gguf"))
            let handle = try FileHandle(forWritingTo: sparse)
            try handle.truncate(atOffset: 256 * 1024 * 1024)
            try handle.close()
            let report = try LocalModelScanner.scan(root: root)
            XCTAssertEqual(report.models.count, 3)
            XCTAssertEqual(report.totalBytes, 256 * 1024 * 1024 + 66)
            XCTAssertEqual(report.sharedBytes, 0)
            XCTAssertFalse(report.limited)
        }
    }

    func testCancellationAndUnavailableRootRestoreThreadPolicy() throws {
        try fixture { root in
            let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
            let before = getiopolicy_np(policy, IOPOL_SCOPE_THREAD)
            XCTAssertThrowsError(try LocalModelScanner.scan(root: root.appending(path: "missing")))
            XCTAssertEqual(getiopolicy_np(policy, IOPOL_SCOPE_THREAD), before)
            try write(Data(count: 1), root.appending(path: "file.gguf"))
            var checks = 0
            XCTAssertThrowsError(try LocalModelScanner.scan(root: root) {
                XCTAssertEqual(getiopolicy_np(policy, IOPOL_SCOPE_THREAD), IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                checks += 1
                return checks > 2
            }) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertEqual(getiopolicy_np(policy, IOPOL_SCOPE_THREAD), before)
        }
    }
}
