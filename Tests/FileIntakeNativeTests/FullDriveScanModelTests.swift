import Foundation
import XCTest
@testable import FileIntakeNativeApp

@MainActor
final class FullDriveScanModelTests: XCTestCase {
    private func fixture() throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 8192).write(to: folder.appendingPathComponent("example"))
        return (root, folder)
    }

    private func finish(_ model: FullDriveScanModel) async throws {
        let limit = ContinuousClock.now.advanced(by: .seconds(5))
        while model.isRunning && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(model.isRunning)
    }

    func testExplicitStartDrillAndBack() async throws {
        let (root, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = FullDriveScanModel()
        model.select(root)
        XCTAssertNil(model.page)
        XCTAssertFalse(model.isRunning)
        model.start(protectedPaths: ["/"])
        try await finish(model)
        let page = try XCTUnwrap(model.page)
        XCTAssertEqual(page.scope, root)
        XCTAssertTrue(page.review.isEmpty)
        let child = try XCTUnwrap(page.children.first)
        model.tab = .review
        model.drill(child.url, protectedPaths: [])
        try await finish(model)
        XCTAssertEqual(model.page?.scope, child.url)
        XCTAssertEqual(model.tab, .children)
        XCTAssertTrue(model.canGoBack)
        try Data([1]).write(to: child.url.appendingPathComponent("new"))
        model.refreshFolder(protectedPaths: [])
        try await finish(model)
        XCTAssertEqual(model.page?.scope, child.url)
        XCTAssertEqual(model.progress?.files, 2)
        XCTAssertEqual(model.tab, .children)
        model.back()
        XCTAssertEqual(model.page?.scope, root)
        XCTAssertEqual(model.progress?.files, 1)
        XCTAssertFalse(model.canGoBack)
        model.start(protectedPaths: [])
        model.stop()
        XCTAssertEqual(model.progress?.files, page.totals.files)
        XCTAssertEqual(model.status, "Stopped · Showing previous report")
    }

    func testStopRestartAndDisconnectIgnoreLateEvents() async throws {
        let (root, child) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = FullDriveScanModel()
        model.select(root)
        model.start(protectedPaths: [])
        model.stop()
        XCTAssertFalse(model.isRunning)
        model.select(child)
        model.start(protectedPaths: [])
        try await finish(model)
        XCTAssertEqual(model.page?.scope, child)
        model.start(protectedPaths: [])
        model.disconnected()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(model.page)
        XCTAssertNil(model.progress)
        XCTAssertFalse(model.isRunning)
        XCTAssertEqual(model.status, "Selected drive disconnected.")
    }

    func testInventorySavedInsideScopeDoesNotCountItself() async throws {
        let (root, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = FullDriveScanModel()
        model.select(root)
        let destination = root.appendingPathComponent("private-inventory.jsonl", isDirectory: false)
        model.start(protectedPaths: [], inventoryDestination: destination)
        try await finish(model)
        let page = try XCTUnwrap(model.page)
        XCTAssertEqual(page.inventoryURL, destination)
        XCTAssertEqual(page.totals.files, 1)
        let data = try String(contentsOf: destination, encoding: .utf8)
        XCTAssertTrue(data.contains("example"))
        XCTAssertFalse(data.contains(".partial"))
        XCTAssertNil(model.exportError)
        model.start(protectedPaths: [], inventoryDestination: destination)
        try await finish(model)
        XCTAssertNotNil(model.exportError)
        XCTAssertEqual(model.page?.started, page.started)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), data)
    }
}
