import XCTest
@testable import FileIntakeNativeCore

final class FolderReviewHintTests: XCTestCase {
    private func url(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

    func testReviewMeansInspectNotDelete() {
        let policy = FolderReviewPolicy()
        for path in ["/Users/test/Library/Caches", "/Users/test/Library/Developer/Xcode/DerivedData",
                     "/Users/test/Downloads", "/Volumes/Scratch/demo/node_modules",
                     "/System/Volumes/Data/Users/test/demo/.build"] {
            XCTAssertNotNil(policy.hint(for: url(path)), path)
        }
        for path in ["/Library/Caches", "/Users/test/Pictures/December", "/Users/test/P.photoslibrary/Downloads",
                     "/Users/test/demo/node_modules/lib/.build", "/Users/test/Library/CloudStorage/Sync/Downloads",
                     "/Volumes/Backup/Backups.backupdb/Data/Users/test/Library/Caches"] {
            XCTAssertNil(policy.hint(for: url(path)), path)
        }
    }

    func testProtectedDescendantAncestorAndSpellingAliases() {
        let policy = FolderReviewPolicy(protectedPaths: ["/Users/test/Downloads/only-copy.pdf", "/Users/test/Valuable"])
        XCTAssertNil(policy.hint(for: url("/System/Volumes/Data/Users/test/downloads")))
        XCTAssertNil(policy.hint(for: url("/Users/test/valuable/Demo/.next")))
        XCTAssertNotNil(policy.hint(for: url("/Users/test/Valuable-old/Demo/.next")))
        XCTAssertNil(FolderReviewPolicy(protectedPaths: ["/"]).hint(for: url("/Users/test/Downloads")))
    }

    func testUserLocationsAndVaultsUseConservativeBoundaries() {
        for path in ["/Users/test/Desktop/Series", "/Users/test/Documents/Letters", "/Volumes/Disk/Users/test/Movies/Film"] {
            XCTAssertEqual(FolderLocation(FolderReviewHint.reviewPath(url(path))).rule, .personal, path)
        }
        for path in ["/Volumes/Backup Disk/Users/test/Downloads", "/Users/test/Library/Application Support/thing/Caches",
                     "/Users/test/work/Release.xcarchive/node_modules", "/Users/test/Library/MobileSync/Backup/Caches",
                     "/Users/test/Library/Caches/app/inner/node_modules", "/Volumes/Data/Library/Developer/Xcode/DerivedData",
                     "/Users/test/work/Users/someone/Library/Caches/app", "/Users/test/work/.gradle",
                     "/Users/test/Library/CloudStorage/Sync/Desktop/Project", "/Users/test/Pictures/Recently Deleted"] {
            XCTAssertNil(FolderReviewHint.forURL(url(path)), path)
        }
        let min: Int64 = 256 << 20
        let signals = ManifestSignals()
        XCTAssertFalse(AdviceRule.personal.qualifies(bytes: min, older: min - 1, packages: 0, local: signals))
        XCTAssertFalse(AdviceRule.personal.qualifies(bytes: min * 2 + 1, older: min, packages: 0, local: signals))
        XCTAssertTrue(AdviceRule.personal.qualifies(bytes: min * 2, older: min, packages: 0, local: signals))
    }
}
