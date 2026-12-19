@testable import FileIntakeNativeCore
import Foundation
import XCTest

final class ScanExportSummaryTests: XCTestCase {
    private let fm = FileManager.default
    private func fixture(_ body: (URL) throws -> Void) throws {
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: url) }
        try body(url)
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testSummaryContainsEvidenceDiskSnapshotCoverageAndAdviceInstructionsNotFileContents() throws {
        try fixture { root in
            let account = "private-user-\(UUID().uuidString)"
            let scope = root.appendingPathComponent("Users/\(account)", isDirectory: true)
            let label = "Review # % ? \"\n folder"
            let folder = scope.appendingPathComponent(label, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let secret = "content-only-\(UUID().uuidString)"
            let leaf = "top file #?%.txt"
            try (Data(secret.utf8) + Data(repeating: 3, count: 8192)).write(to: folder.appendingPathComponent(leaf))
            let report = DriveFolderScan.run(roots: [scope, scope.appendingPathComponent("missing")],
                                             cancelled: { false }, progress: { _ in })
            let disk = StorageVolume(url: scope, name: "Fixture disk", availableBytes: nil, totalBytes: 12345)
            let start = Date(timeIntervalSince1970: 0), end = Date(timeIntervalSince1970: 42)
            let data = try ScanExport.summary(report: report, scope: scope, volume: disk, started: start, finished: end)
            let json = try object(data)
            let text = String(decoding: data, as: UTF8.self)
            for value in [secret, account] { XCTAssertFalse(text.contains(value)) }
            XCTAssertEqual(json["startedAt"] as? String, "1970-01-01T00:00:00Z")
            XCTAssertEqual(json["completedAt"] as? String, "1970-01-01T00:00:42Z")
            XCTAssertNotNil(json["exportedAt"] as? String)
            XCTAssertEqual(json["pathPrivacy"] as? String, "hideHomeUsername")
            XCTAssertTrue(try XCTUnwrap(json["scope"] as? String).hasSuffix("/Users/<user>"))
            let volume = try XCTUnwrap(json["disk"] as? [String: Any])
            XCTAssertEqual(volume["name"] as? String, disk.name)
            XCTAssertEqual(volume["mountPath"] as? String, json["scope"] as? String)
            XCTAssertEqual(volume["totalBytes"] as? Int, 12345)
            XCTAssertNil(volume["availableBytes"])
            let coverage = try XCTUnwrap(json["coverage"] as? [String: Any])
            XCTAssertEqual(coverage["allocatedBytes"] as? Int64, report.progress.bytes)
            XCTAssertEqual(coverage["files"] as? Int, 1)
            XCTAssertEqual(coverage["skipped"] as? Int, report.progress.skipped)
            XCTAssertGreaterThan(report.progress.skipped, 0)
            XCTAssertEqual(coverage["skippedReasons"] as? [String: Int], report.skippedReasons)
            XCTAssertEqual(coverage["status"] as? String, "partial")
            XCTAssertEqual(json["reviewCoveredBytes"] as? Int64, report.reviewCoveredBytes)
            XCTAssertEqual(json["reviewFolderCount"] as? Int, report.reviewFolderCount)
            XCTAssertNotNil(json["advisorInstructions"] as? [String: Any])
            let row = try XCTUnwrap((json["largest"] as? [[String: Any]])?.first)
            XCTAssertEqual(row["path"] as? String, (json["scope"] as? String).map { $0 + "/" + label })
            let evidence = try XCTUnwrap(report.largest.first)
            XCTAssertEqual(row["allocatedBytes"] as? Int64, evidence.bytes)
            XCTAssertEqual(row["olderBytes"] as? Int64, evidence.olderBytes)
            XCTAssertEqual(row["downloadPackageBytes"] as? Int64, evidence.downloadPackageBytes)
            XCTAssertNotNil(row["latestModified"] as? String)
            let file = try XCTUnwrap((json["largestFiles"] as? [[String: Any]])?.first)
            XCTAssertEqual(file["path"] as? String, (row["path"] as? String).map { $0 + "/" + leaf })
            XCTAssertEqual(file["kind"] as? String, "file")
            XCTAssertEqual(file["allocatedBytes"] as? Int64, evidence.bytes)
            let skipped = try XCTUnwrap((json["skippedEntries"] as? [[String: Any]])?.first)
            XCTAssertEqual(skipped["path"] as? String, (json["scope"] as? String).map { $0 + "/missing" })
            XCTAssertEqual(skipped["note"] as? String, report.skippedEntries.first?.note)
            XCTAssertNil(skipped["allocatedBytes"])

            let raw = try object(ScanExport.summary(report: report, scope: scope, volume: disk, started: start,
                                                    finished: end, hideHome: false))
            XCTAssertEqual(raw["scope"] as? String, scope.path)
            XCTAssertEqual((raw["disk"] as? [String: Any])?["mountPath"] as? String, scope.path)
            XCTAssertEqual((raw["largestFiles"] as? [[String: Any]])?.first?["path"] as? String,
                           folder.appendingPathComponent(leaf).path)
        }
    }

    func testMissingDatesAndCapacityAreNotZeroOrExportTimeAndCancelledReportIsRefused() throws {
        try fixture { root in
            let report = DriveFolderScan.run(roots: [root], cancelled: { false }, progress: { _ in })
            let json = try object(ScanSummaryExport.data(report: report, scope: root))
            for key in ["startedAt", "completedAt", "disk"] { XCTAssertNil(json[key]) }
            XCTAssertEqual((json["coverage"] as? [String: Any])?["status"] as? String, "completed")
            XCTAssertEqual((json["children"] as? [[String: Any]])?.count, 0)
            let stopped = DriveFolderScan.run(roots: [root], cancelled: { true }, progress: { _ in })
            XCTAssertThrowsError(try ScanSummaryExport.data(report: stopped, scope: root)) {
                XCTAssertTrue($0 is CancellationError)
            }
        }
    }

    func testUnionAndAdviceComeFromReportNotFromRankedRowSums() throws {
        try fixture { root in
            let advice = FolderAdvice(category: "Example", reason: "Evidence", nextStep: "Inspect", recovery: "Restore")
            let row = FolderFootprint(url: root, bytes: 42, files: 1, skipped: 0, latestModified: nil,
                                      latestAccessed: Date(timeIntervalSince1970: 0), olderBytes: 40,
                                      downloadPackageBytes: 30, advice: advice)
            func entry(_ i: Int, kind: String) -> ScanInventoryEntry {
                .init(kind: kind, path: root.path + "/Users/private-fixture/\(kind)-\(i)", allocatedBytes: nil,
                      modified: nil, accessed: nil, note: nil)
            }
            let report = DriveFolderReport(largest: [row], review: [row], children: [row],
                                           largestFiles: (0..<51).map { entry($0, kind: "file") },
                                           progress: .init(), cancelled: false, skippedReasons: [:],
                                           skippedEntries: (0..<201).map { entry($0, kind: "skipped") }, reviewCoveredBytes: 7000,
                                           reviewFolderCount: DriveFolderScan.resultLimit + 1)
            let data = try ScanSummaryExport.data(report: report, scope: root)
            let json = try object(data)
            XCTAssertEqual(json["reviewCoveredBytes"] as? Int, 7000)
            XCTAssertEqual(json["reviewFolderCount"] as? Int, DriveFolderScan.resultLimit + 1)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-fixture"))
            XCTAssertEqual((json["largestFiles"] as? [[String: Any]])?.count, 50)
            XCTAssertEqual((json["skippedEntries"] as? [[String: Any]])?.count, 200)
            for group in ["largest", "review", "children"] {
                let row = try XCTUnwrap((json[group] as? [[String: Any]])?.first)
                XCTAssertNil(row["latestModified"])
                XCTAssertEqual(row["latestAccessed"] as? String, "1970-01-01T00:00:00Z")
                XCTAssertEqual(row["advice"] as? [String: String], ["category": "Example", "reason": "Evidence",
                                                                   "nextStep": "Inspect", "recovery": "Restore"])
            }
        }
    }
}
