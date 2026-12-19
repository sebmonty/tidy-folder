import Foundation
import XCTest
@testable import FileIntakeNativeApp

@MainActor
final class FinderAutomationSettingsTests: XCTestCase {
    private let modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Automation"
    private let legacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
    private let generic = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"

    private func assertRoute(accepting accepted: String?, attempts expected: [String],
                             file: StaticString = #filePath, line: UInt = #line) {
        var attempts: [String] = []
        let opened = FinderAutomationSettings.open { url in
            guard attempts.count < expected.count else {
                XCTFail("Unexpected extra launch: \(url)", file: file, line: line)
                return true
            }
            attempts.append(url.absoluteString)
            return url.absoluteString == accepted
        }
        XCTAssertEqual(attempts, expected, file: file, line: line)
        XCTAssertEqual(opened, accepted != nil, file: file, line: line)
    }

    func testModernAutomationAcceptedStopsImmediately() {
        assertRoute(accepting: modern, attempts: [modern])
    }

    func testLegacyAutomationAcceptedSkipsGenericPane() {
        assertRoute(accepting: legacy, attempts: [modern, legacy])
    }

    func testGenericPrivacyPaneAcceptedAfterBothAutomationLinksFail() {
        assertRoute(accepting: generic, attempts: [modern, legacy, generic])
    }

    func testAllThreeRejectedReturnsFalse() {
        assertRoute(accepting: nil, attempts: [modern, legacy, generic])
    }
}
