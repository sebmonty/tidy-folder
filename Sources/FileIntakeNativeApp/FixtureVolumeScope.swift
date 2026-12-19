#if FIXTURE_QA
import Foundation

// Only present in the isolated macOS UI test executable, never the release app.
enum FixtureVolumeScope {
    static func allows(_ url: URL) -> Bool {
        let parts = url.standardizedFileURL.pathComponents
        let prefix = "TidyFixture-"
        guard parts.count >= 3, parts[0] == "/", parts[1] == "Volumes",
              parts[2].hasPrefix(prefix) else { return false }
        return UUID(uuidString: String(parts[2].dropFirst(prefix.count))) != nil
    }
}
#endif
