import Foundation
import XCTest
@testable import FileIntakeNativeCore

final class StorageVolumeTests: XCTestCase {
    func testVisibleMountInventory() {
        let paths = ["/Volumes/B", "/", "/System/Volumes/Data", "/Volumes/A", "/Volumes/B"]
        let volumes = StorageVolumeReader.inventory(paths.map { URL(fileURLWithPath: $0) }) { url in
            (url.path == "/" ? nil : "Shared name", url.path == "/" ? nil : 0, 100)
        }
        XCTAssertEqual(volumes.map(\.id), ["/", "/Volumes/A", "/Volumes/B"])
        XCTAssertTrue(volumes[0].isStartup)
        XCTAssertNil(volumes[0].availableBytes)
        XCTAssertEqual(volumes[1].availableBytes, 0)
        XCTAssertEqual(volumes[2].totalBytes, 100)
    }

    func testStartupSurvivesMissingEnumerationAndInvalidCapacity() {
        let volumes = StorageVolumeReader.inventory([]) { _ in (nil, -1, nil) }
        XCTAssertEqual(volumes.map(\.name), ["Startup Disk"])
        XCTAssertNil(volumes.first?.availableBytes)
        XCTAssertNil(volumes.first?.totalBytes)
    }
}
