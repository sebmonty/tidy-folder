import Darwin
import Foundation
import XCTest
@testable import FileIntakeNativeCore

final class TrashPreviewTests: XCTestCase {
    // Only synthetic roots under the OS temporary directory. No Trash API or deletes.
    private struct Fixture {
        let root: URL
        let uid: uid_t = 4242
        var home: URL { path("home") }
        var volume: URL { path("disk") }

        init() throws {
            // Foundation can abbreviate /private/var back to the /var symlink.
            guard let physical = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw POSIXError(.EIO) }
            defer { free(physical) }
            root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
                .appendingPathComponent("TrashPreviewTests-" + UUID().uuidString, isDirectory: true)
            try directory("home")
            try directory("disk")
        }

        func path(_ name: String) -> URL { root.appendingPathComponent(name, isDirectory: false) }

        func directory(_ name: String) throws {
            try FileManager.default.createDirectory(at: path(name), withIntermediateDirectories: true)
        }

        @discardableResult
        func file(_ name: String, bytes: Int = 8192) throws -> Int64 {
            let url = path(name)
            try Data(repeating: 42, count: bytes).write(to: url, options: .withoutOverwriting)
            var s = stat()
            guard lstat(url.path, &s) == 0 else { throw POSIXError(.EIO) }
            return Int64(s.st_blocks) * 512
        }

        func link(_ name: String, to target: String) throws {
            try FileManager.default.createSymbolicLink(at: path(name), withDestinationURL: path(target))
        }

        func measure(_ mounts: [TrashPreview.Volume]? = nil, cancelled: () -> Bool = { false }) -> TrashPreview {
            TrashPreview.measure(home: home, volumes: mounts ?? [.init(volume)], uid: uid, cancelled: cancelled)
        }
    }

    func testFinderEligibleLocalMountPolicyWithoutOpeningAnyMount() {
        let local = UInt32(MNT_LOCAL), hidden = UInt32(MNT_DONTBROWSE)
        func eligible(_ path: String, _ kind: String, _ flags: UInt32) -> Bool {
            TrashPreview.eligibleMount(URL(fileURLWithPath: path, isDirectory: true), kind: kind, flags: flags)
        }
        XCTAssertTrue(eligible("/", "hfs", local | UInt32(MNT_ROOTFS)))
        XCTAssertTrue(eligible("/Volumes/External", "exfat", local))
        XCTAssertTrue(eligible("/System/Volumes/Data", "apfs", local | hidden))
        XCTAssertFalse(eligible("/System/Volumes/Data", "smbfs", hidden))
        XCTAssertFalse(eligible("/System/Volumes/Preboot", "apfs", local))
        XCTAssertFalse(eligible("/System/Volumes/VM", "apfs", local | hidden))
        XCTAssertFalse(eligible("/dev", "devfs", local))
        XCTAssertFalse(eligible("/net", "autofs", local))
        XCTAssertFalse(eligible("/Volumes/Server", "smbfs", 0))
        XCTAssertFalse(eligible("/Volumes/Hidden", "apfs", local | hidden))
        XCTAssertFalse(eligible("/Volumes/Trigger", "apfs", local | UInt32(MNT_AUTOMOUNTED)))
        XCTAssertFalse(eligible("/", "apfs", local | UInt32(MNT_ROOTFS | MNT_SNAPSHOT)))
        XCTAssertFalse(eligible("/Volumes/Disk/.Trashes/777/mounted", "apfs", local))
    }

    func testAggregatesOwnTreesCountsLinksAndChargesAllocationOnceAcrossRoots() throws {
        let f = try Fixture()
        try f.directory("home/.Trash/nested/empty")
        try f.directory("disk/.Trashes/4242/sub")
        try f.directory("disk/.Trashes/4243")
        let a = try f.file("home/.Trash/nested/file")
        let b = try f.file("disk/.Trashes/4242/sub/.hidden", bytes: 16_384)
        try f.file("disk/.Trashes/4243/not-ours")
        try FileManager.default.linkItem(at: f.path("home/.Trash/nested/file"), to: f.path("disk/.Trashes/4242/alias"))
        try f.link("home/.Trash/link-to-folder", to: "disk/.Trashes/4243")
        try f.link("home/.Trash/broken", to: "does-not-exist")
        XCTAssertEqual(mkfifo(f.path("disk/.Trashes/4242/pipe").path, 0o600), 0)
        // A shared .Trashes can permit traversal by UID but deny listing of sibling UIDs.
        XCTAssertEqual(chmod(f.path("disk/.Trashes").path, 0o111), 0)
        let p = f.measure([.init(f.volume), .init(f.volume), .init(f.path("disk/."))])
        XCTAssertTrue(p.isComplete)
        XCTAssertEqual(p.skipped, 0)
        XCTAssertEqual(p.files, 3)
        XCTAssertEqual(p.folders, 3)
        XCTAssertEqual(p.otherItems, 3)
        XCTAssertEqual(p.itemCount, 9)
        XCTAssertEqual(p.allocatedBytes, a + b)
    }

    func testMissingTrashAndUIDAreEmptyAndAreNeverCreated() throws {
        let f = try Fixture()
        XCTAssertEqual(f.measure().itemCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.path("home/.Trash").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.path("disk/.Trashes").path))
        try f.directory("disk/.Trashes/4243")
        try f.file("disk/.Trashes/4243/private")
        XCTAssertEqual(f.measure().itemCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.path("disk/.Trashes/4242").path))
    }

    func testSymlinksInRootSelectionNeverBecomeTrash() throws {
        let f = try Fixture()
        try f.directory("outside/4242")
        try f.file("outside/4242/private")
        try f.link("home/.Trash", to: "outside/4242")
        try f.link("disk/.Trashes", to: "outside")
        try f.directory("second/.Trashes")
        try f.link("second/.Trashes/4242", to: "outside/4242")
        try f.link("alias", to: "second")
        try f.directory("second/nested-volume")
        let p = f.measure([.init(f.volume), .init(f.path("second")), .init(f.path("alias/nested-volume"))])
        XCTAssertEqual(p.issues, [.unavailable: 4])
        XCTAssertNil(p.itemCount)
        XCTAssertEqual(p.observedItemCount, 0)
        XCTAssertEqual(p.allocatedBytes, 0)
    }

    func testMissingAnchorsAndReusedMountpointAreNotEmptyTrash() throws {
        let f = try Fixture()
        try f.directory("disk/.Trashes/4242")
        try f.file("disk/.Trashes/4242/not-original-disk")
        let original = TrashPreview.VolumeID(first: 1, second: 2)
        let replacement = TrashPreview.VolumeID(first: 3, second: 4)
        let p = TrashPreview.measure(home: f.path("missing-home"),
                                    volumes: [.init(f.path("missing-mount")), .init(f.volume, expectedID: original)],
                                    uid: f.uid, volumeOf: { _ in replacement }, cancelled: { false })
        XCTAssertNil(p.itemCount)
        XCTAssertEqual(p.observedItemCount, 0)
        XCTAssertEqual(p.skipped, 3)
        XCTAssertEqual(p.issues, [.unavailable: 1, .disconnected: 2])
    }

    func testPermissionDeniedPreservesKnownPartialTotals() throws {
        try XCTSkipIf(geteuid() == 0, "Root bypasses the fixture's directory permissions")
        let f = try Fixture()
        try f.directory("home/.Trash")
        let bytes = try f.file("home/.Trash/readable")
        try f.directory("disk/.Trashes/4242")
        XCTAssertEqual(chmod(f.path("disk/.Trashes/4242").path, 0), 0)
        let p = f.measure()
        XCTAssertNil(p.itemCount)
        XCTAssertEqual(p.observedItemCount, 1)
        XCTAssertEqual(p.allocatedBytes, bytes)
        XCTAssertEqual(p.issues, [.permissionDenied: 1])
        XCTAssertFalse(p.cancelled)
    }

    func testMountBoundaryInsideTrashIsNotTraversedEvenWithSameDeviceNumber() throws {
        let f = try Fixture()
        try f.directory("home/.Trash/mount")
        try f.file("home/.Trash/mount/not-trash")
        let bytes = try f.file("home/.Trash/counted")
        var boundary = stat()
        XCTAssertEqual(lstat(f.path("home/.Trash/mount").path, &boundary), 0)
        let p = TrashPreview.measure(home: f.home, volumes: [], uid: f.uid, volumeOf: { fd in
            var s = stat()
            guard fstat(fd, &s) == 0 else { return nil }
            return .init(first: 1, second: s.st_ino == boundary.st_ino ? 2 : 1)
        }, cancelled: { false })
        XCTAssertEqual(p.itemCount, 1)
        XCTAssertEqual(p.files, 1)
        XCTAssertEqual(p.folders, 0)
        XCTAssertEqual(p.allocatedBytes, bytes)
    }

    func testCancellationIsIncompleteEvenWithoutIOErrors() throws {
        let f = try Fixture()
        try f.directory("home/.Trash")
        for i in 0..<20 { try f.file("home/.Trash/file-\(i)") }
        var checks = 0
        let p = f.measure(cancelled: { checks += 1; return checks > 8 })
        XCTAssertTrue(p.cancelled)
        XCTAssertNil(p.itemCount)
        XCTAssertGreaterThan(p.files, 0)
        XCTAssertLessThan(p.files, 20)
        XCTAssertEqual(p.skipped, 0)
        let empty = f.measure(cancelled: { true })
        XCTAssertTrue(empty.cancelled)
        XCTAssertEqual(empty.observedItemCount, 0)
        XCTAssertNil(empty.itemCount)
    }
}
