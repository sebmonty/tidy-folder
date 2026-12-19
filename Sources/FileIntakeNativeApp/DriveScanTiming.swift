import CryptoKit
import Foundation

@MainActor
final class DriveScanTiming {
    struct ScopeID {
        let volume: UUID
        let directory: UInt64

        func key(fullVolume: Bool) -> String {
            let id = "\(volume.uuidString):\(directory):\(fullVolume ? "full" : "folder")"
            return Data(SHA256.hash(data: Data(id.utf8))).base64EncodedString()
        }
    }

    struct Store {
        let read: () -> Data?
        let write: (Data) -> Void
    }

    private struct Baseline: Codable {
        let items: Int
        let skipped: Int
        let finished: Date

        func comparable(items seen: Int, skipped current: Int) -> Bool {
            guard seen < items, current >= 0 else { return false }
            // Skips can cluster by subtree. Allow noise in either direction, without
            // comparing the first few callbacks against an entire drive's final skips.
            let expected = Double(skipped) * (Double(seen) / Double(items))
            return abs(Double(current) - expected) <= max(10, expected / 2)
        }
    }

    private struct Run {
        let start: TimeInterval
        let scope: URL
        let fullVolume: Bool
        let key: String?
        let baseline: Baseline?
    }

    private static let minimumItems = 100
    private static let maxAge: TimeInterval = 30 * 24 * 60 * 60
    private let uptime: () -> TimeInterval
    private let now: () -> Date
    private let identify: (URL) -> ScopeID?
    private let store: Store
    private var run: Run?

    convenience init() {
        #if FIXTURE_QA
        var fixtureData: Data?
        let store = Store(read: { fixtureData }, write: { fixtureData = $0 })
        #else
        let key = "DriveScanTiming.baselines.v1"
        let store = Store(read: { UserDefaults.standard.data(forKey: key) },
                          write: { UserDefaults.standard.set($0, forKey: key) })
        #endif
        self.init(uptime: { ProcessInfo.processInfo.systemUptime }, now: Date.init,
                  identify: Self.scopeID, store: store)
    }

    init(uptime: @escaping () -> TimeInterval, now: @escaping () -> Date,
         identify: @escaping (URL) -> ScopeID?, store: Store) {
        self.uptime = uptime
        self.now = now
        self.identify = identify
        self.store = store
    }

    private nonisolated static func scopeID(_ scope: URL) -> ScopeID? {
        guard scope.isFileURL else { return nil }
        // A retained inventory URL can have cached resource values from a previous mount.
        let url = URL(fileURLWithPath: scope.path, isDirectory: true)
        guard let raw = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString,
              let volume = UUID(uuidString: raw),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              let inode = attributes[.systemFileNumber] as? NSNumber, inode.uint64Value != 0
        else { return nil }
        return ScopeID(volume: volume, directory: inode.uint64Value)
    }

    private func recent(at date: Date) -> [String: Baseline] {
        guard let data = store.read(),
              let records = try? JSONDecoder().decode([String: Baseline].self, from: data)
        else { return [:] }
        return records.filter {
            Self.usable(items: $0.value.items, skipped: $0.value.skipped) &&
                (0...Self.maxAge).contains(date.timeIntervalSince($0.value.finished))
        }
    }

    func begin(scope: URL, isFullVolume: Bool) {
        let start = uptime()
        let key = identify(scope)?.key(fullVolume: isFullVolume)
        let baseline = key.flatMap { recent(at: now())[$0] }
        run = Run(start: start, scope: scope, fullVolume: isFullVolume, key: key, baseline: baseline)
    }

    func update(files: Int, folders: Int, skipped: Int = 0) -> String {
        guard let run else { return "" }
        let elapsed = max(0, uptime() - run.start)
        var stats = ["\(Self.duration(elapsed)) elapsed"]
        guard let items = Self.total(files, folders) else { return stats[0] }
        let rate = elapsed >= 1 ? Double(items) / elapsed : nil
        if let rate {
            let value = rate > 0 && rate < 0.1 ? "<0.1" :
                String(format: rate > 0 && rate < 10 ? "%.1f" : "%.0f",
                       locale: Locale(identifier: "en_US_POSIX"), rate)
            stats.append("\(value) items/s")
        } else {
            stats.append("Measuring rate")
        }
        if let prior = run.baseline, prior.comparable(items: items, skipped: skipped) {
            let percent = Int(100 * Double(items) / Double(prior.items))
            let value = items > 0 && percent == 0 ? "<1" : (percent >= 100 ? ">99" : "~\(percent)")
            stats.append("\(value)% of prior visible items")
            if let rate, rate > 0 {
                stats.append("~\(Self.duration((Double(prior.items - items) / rate).rounded(.up))) left")
            }
        }
        return stats.joined(separator: " \u{00B7} ")
    }

    func finish(files: Int, folders: Int, skipped: Int) {
        defer { run = nil }
        guard let run, let key = run.key,
              let items = Self.total(files, folders), Self.usable(items: items, skipped: skipped),
              key == identify(run.scope)?.key(fullVolume: run.fullVolume)
        else { return }
        let date = now()
        var records = recent(at: date)
        if records[key] == nil, records.count >= 32,
           let oldest = records.min(by: { $0.value.finished < $1.value.finished }) {
            records.removeValue(forKey: oldest.key)
        }
        records[key] = Baseline(items: items, skipped: skipped, finished: date)
        if let data = try? JSONEncoder().encode(records) { store.write(data) }
    }

    func stop() { run = nil }

    private static func usable(items: Int, skipped: Int) -> Bool {
        items >= minimumItems && skipped >= 0 && skipped <= items / 1_000
    }

    private static func total(_ files: Int, _ folders: Int) -> Int? {
        let (items, overflow) = files.addingReportingOverflow(folders)
        return files >= 0 && folders >= 0 && !overflow ? items : nil
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds < Double(Int.max) else { return ">1y" }
        let s = Int(seconds)
        if s >= 3600 { return "\(s / 3600)h \(s % 3600 / 60)m" }
        if s >= 60 { return "\(s / 60)m \(s % 60)s" }
        return "\(s)s"
    }
}
