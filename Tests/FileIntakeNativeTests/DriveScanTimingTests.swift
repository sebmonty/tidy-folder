import Foundation
import XCTest
@testable import FileIntakeNativeApp

@MainActor
final class DriveScanTimingTests: XCTestCase {
    @MainActor
    private final class Fixture {
        let scope = URL(fileURLWithPath: "/fixture/confidential-mount/private-folder", isDirectory: true)
        var volume: UUID? = UUID(uuidString: "B40F89CA-FBDC-41DF-AF17-2D56D9A22FA8")
        var directory: UInt64 = 12345
        var uptime = 10.0
        var date = Date(timeIntervalSince1970: 1_700_000_000)
        var saved: Data?
        var writes = 0

        func timing() -> DriveScanTiming {
            DriveScanTiming(uptime: { self.uptime }, now: { self.date }, identify: { _ in
                self.volume.map { DriveScanTiming.ScopeID(volume: $0, directory: self.directory) }
            }, store: .init(read: { self.saved }, write: { self.saved = $0; self.writes += 1 }))
        }

        func record(items: Int = 1_000, skipped: Int = 0) {
            let timing = timing()
            timing.begin(scope: scope, isFullVolume: true)
            uptime += 30
            timing.finish(files: items - 1, folders: 1, skipped: skipped)
        }
    }

    private func assertRateOnly(_ line: String, file: StaticString = #filePath, line number: UInt = #line) {
        XCTAssertTrue(line.contains("elapsed"), file: file, line: number)
        XCTAssertTrue(line.contains("items/s"), file: file, line: number)
        XCTAssertFalse(line.contains("%"), file: file, line: number)
        XCTAssertFalse(line.contains("left"), file: file, line: number)
    }

    func testFirstScanMeasuresCurrentRateWithMonotonicTime() {
        let f = Fixture(), timing = f.timing()
        timing.begin(scope: f.scope, isFullVolume: true)
        XCTAssertEqual(timing.update(files: 0, folders: 0), "0s elapsed \u{00B7} Measuring rate")
        f.date.addTimeInterval(-3600)
        f.uptime += 10
        let line = timing.update(files: 80, folders: 20)
        XCTAssertEqual(line, "10s elapsed \u{00B7} 10 items/s")
        XCTAssertEqual(f.writes, 0)
    }

    func testCompletedPartialEstimatesPriorVisibleItemsAtCurrentPace() throws {
        let f = Fixture()
        f.record(items: 3_000_000, skipped: 2_500)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(f.saved)) as? [String: [String: Any]])
        XCTAssertEqual(json.count, 1)
        let entry = try XCTUnwrap(json.first)
        XCTAssertEqual(Data(base64Encoded: entry.key)?.count, 32)
        XCTAssertEqual(Set(entry.value.keys), ["items", "skipped", "finished"])
        XCTAssertEqual(entry.value["skipped"] as? Int, 2_500)
        XCTAssertEqual(entry.value["items"] as? Int, 3_000_000)
        XCTAssertTrue(entry.value["finished"] is NSNumber)

        let timing = f.timing()
        timing.begin(scope: f.scope, isFullVolume: true)
        f.uptime += 60
        let line = timing.update(files: 1_450_000, folders: 50_000, skipped: 1_220)
        XCTAssertTrue(line.contains("~50% of prior visible items"))
        XCTAssertTrue(line.contains("~1m 0s left"))
        // A stall changes the ETA without changing the prior-item percentage.
        f.uptime += 60
        XCTAssertTrue(timing.update(files: 1_450_000, folders: 50_000, skipped: 1_220).contains("~2m 0s left"))
    }

    func testSkipDivergenceInEitherDirectionAndExhaustedWorkloadSuppressEstimates() {
        let f = Fixture()
        f.record(items: 3_000_000, skipped: 2_500)
        let timing = f.timing()
        timing.begin(scope: f.scope, isFullVolume: true)
        f.uptime += 60
        XCTAssertTrue(timing.update(files: 9, folders: 1, skipped: 0).contains("<1%"))
        assertRateOnly(timing.update(files: 10_000, folders: 1, skipped: 250))
        assertRateOnly(timing.update(files: 2_700_000, folders: 1, skipped: 10))
        XCTAssertTrue(timing.update(files: 2_999_998, folders: 1, skipped: 2_500).contains("~99%"))
        assertRateOnly(timing.update(files: 2_999_999, folders: 1, skipped: 2_500))
        assertRateOnly(timing.update(files: 4_000_000, folders: 1, skipped: 2_500))
    }

    func testCancelledSmallAndExcessivelyPartialRunsDoNotReplaceBaseline() {
        let f = Fixture()
        f.record(items: 3_000_000, skipped: 3_001)
        f.record(items: 99)
        XCTAssertNil(f.saved)
        f.record(items: 3_000_000, skipped: 3_000)
        let baseline = f.saved
        let timing = f.timing()
        timing.begin(scope: f.scope, isFullVolume: true)
        f.uptime += 10
        _ = timing.update(files: 300, folders: 20)
        timing.stop()
        timing.finish(files: 4_000_000, folders: 20, skipped: 0)
        XCTAssertEqual(timing.update(files: 0, folders: 0), "")
        f.record(items: 3_000_000, skipped: 30_000)
        XCTAssertEqual(baseline, f.saved)
        XCTAssertEqual(f.writes, 1)
    }

    func testIdentityRequiresVolumeDirectoryAndScanModeNotMountPath() {
        let f = Fixture()
        f.record()
        let timing = f.timing(), original = f.volume
        let moved = URL(fileURLWithPath: "/fixture/renamed-mount/private-folder", isDirectory: true)
        func sample(_ scope: URL, full: Bool = true) -> String {
            timing.begin(scope: scope, isFullVolume: full)
            f.uptime += 10
            return timing.update(files: 480, folders: 20)
        }
        XCTAssertTrue(sample(moved).contains("~50%"))
        assertRateOnly(sample(f.scope, full: false))
        f.directory += 1
        assertRateOnly(sample(f.scope))
        f.directory -= 1
        f.volume = UUID(uuidString: "ED4076CB-8DA4-42CF-AF4F-89881A941495")
        assertRateOnly(sample(f.scope))
        f.volume = original
        timing.finish(files: 400, folders: 1, skipped: 0) // Volume changed mid-scan.
        f.volume = nil
        assertRateOnly(sample(f.scope))
        timing.finish(files: 400, folders: 1, skipped: 0)
        XCTAssertEqual(f.writes, 1)
    }

    func testBaselineAgeUsesAbsoluteTimeAndRejectsFutureAndCorruptHistory() {
        let f = Fixture()
        f.record()
        let timing = f.timing(), finished = f.date
        func sample() -> String {
            timing.begin(scope: f.scope, isFullVolume: true)
            f.uptime += 10
            return timing.update(files: 480, folders: 20)
        }
        f.date = finished.addingTimeInterval(-1)
        assertRateOnly(sample())
        f.date = finished.addingTimeInterval(30 * 86_400)
        XCTAssertTrue(sample().contains("~50%"))
        f.date.addTimeInterval(1)
        assertRateOnly(sample())
        f.date = finished
        f.saved = Data("invalid fixture".utf8)
        assertRateOnly(sample())
    }
}
