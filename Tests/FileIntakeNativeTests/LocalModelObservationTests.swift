@testable import FileIntakeNativeApp
import FileIntakeNativeCore
import XCTest

final class LocalModelObservationTests: XCTestCase {
    func testRedirectDelegateRegistersFoundationCallback() {
        let delegate = LocalModelLoadObserver.LocalOnly()
        XCTAssertTrue(delegate.responds(to: #selector(URLSessionTaskDelegate.urlSession(
            _:task:willPerformHTTPRedirection:newRequest:completionHandler:
        ))))
    }

    func testOnlyExactScannedNamesSurviveSampling() throws {
        let payload = Data("""
            {"models":[{"name":"sample:one","expires_at":"ignored","details":{"unused":1}},
                       {"name":"sample:one"},{"name":"sample:other"},
                       {"model":"team/sample:two"},{"name":"unrelated:tag"},{}]}
            """.utf8)
        let matches = try LocalModelObservations.matches(in: payload, scanned: [
            "sample:one", "sample", "team/sample:two", "sample:three"
        ])
        XCTAssertEqual(matches, ["sample:one", "team/sample:two"])
        XCTAssertThrowsError(try LocalModelObservations.matches(in: Data("{}".utf8), scanned: []))
        let empty = try LocalModelObservations.matches(in: Data(#"{"models":[]}"#.utf8), scanned: ["sample:one"])
        XCTAssertTrue(empty.isEmpty)
    }

    func testRepeatedSamplesCountDistinctDaysAndExpireAfterNinetyDays() {
        var history = LocalModelObservations(saved: [
            "old": [910], "sample": [911, 911, 940, 1001]
        ], today: 1000)
        for _ in 0..<60 { history.record(["sample"], today: 1000) }
        XCTAssertEqual(history.daysByName, ["sample": [911, 940, 1000]])
        history.record([], today: 1001)
        XCTAssertEqual(history.summary(for: "sample", today: 1001)?.daysSeen, 2)
        XCTAssertEqual(history.summary(for: "sample", today: 1001)?.daysSinceLatest, 1)
        XCTAssertNil(history.summary(for: "other", today: 1001))
        let later = LocalModelObservations(saved: history.daysByName, today: 1090)
        XCTAssertTrue(later.daysByName.isEmpty)
    }

    func testLocalDayNotUTCDay() throws {
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 3600))
        let midnight = Date(timeIntervalSince1970: 23 * 3600)
        let day = LocalModelObservations.day(midnight, in: zone)
        XCTAssertEqual(day - 1, LocalModelObservations.day(midnight.addingTimeInterval(-1), in: zone))
        XCTAssertEqual(day, LocalModelObservations.day(midnight.addingTimeInterval(3600), in: zone))
    }
}
