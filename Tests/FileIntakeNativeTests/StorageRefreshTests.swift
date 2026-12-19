import AppKit
import Combine
import XCTest
@testable import FileIntakeNativeApp

final class StorageRefreshTests: XCTestCase {
    @MainActor
    func testInventoryRefreshTriggers() async {
        let center = NotificationCenter()
        let clock = PassthroughSubject<Date, Never>()
        let model = StorageVolumeModel(readVolumes: { [] }, center: center,
                                       ticks: clock.eraseToAnyPublisher())
        func check(_ label: String, _ trigger: () -> Void) async {
            let done = expectation(description: label)
            let observation = model.$lastUpdated.dropFirst().first().sink { _ in done.fulfill() }
            trigger()
            await fulfillment(of: [done], timeout: 3)
            observation.cancel()
        }
        await check("initial read") {}
        await check("manual refresh") { model.refresh() }
        await check("hourly tick") { clock.send(Date()) }
        for event in [NSWorkspace.didWakeNotification, NSWorkspace.didMountNotification,
                      NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            await check(event.rawValue) { center.post(name: event, object: nil) }
        }
    }
}
