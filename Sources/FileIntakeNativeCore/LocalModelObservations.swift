import Foundation

/// Day ordinals avoid storing exact sample times and treat DST transitions
/// as calendar boundaries rather than assuming every day is 24 hours.
public struct LocalModelObservations: Sendable, Equatable {
    public struct Summary: Sendable {
        public let daysSeen: Int
        public let daysSinceLatest: Int
    }

    public static func day(_ date: Date = Date(), in zone: TimeZone = .current) -> Int {
        let localSeconds = date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))
        return Int(floor(localSeconds / 86_400))
    }

    public private(set) var daysByName: [String: [Int]]

    public init(saved: [String: [Int]] = [:], today: Int) {
        daysByName = saved
        trim(today: today)
    }

    public func summary(for name: String, today: Int) -> Summary? {
        guard let days = daysByName[name]?.filter({ (today - 89 ... today).contains($0) }),
              let latest = days.last else { return nil }
        return Summary(daysSeen: days.count, daysSinceLatest: today - latest)
    }

    /// Decode only names. Paths, digests, sizes, expiry times and other server
    /// fields never become part of the observation record.
    public static func matches(in response: Data, scanned: Set<String>) throws -> Set<String> {
        struct Response: Decodable {
            struct Loaded: Decodable {
                let name: String?
                let model: String?
            }
            let models: [Loaded]
        }
        let payload = try JSONDecoder().decode(Response.self, from: response)
        let names = payload.models.compactMap { $0.name ?? $0.model }
        return scanned.intersection(names)
    }

    public mutating func record(_ matches: Set<String>, today: Int) {
        for name in matches where daysByName[name]?.last != today {
            daysByName[name, default: []].append(today)
        }
        trim(today: today)
    }

    private mutating func trim(today: Int) {
        daysByName = daysByName.compactMapValues { days in
            let valid = Set(days.filter { (today - 89 ... today).contains($0) })
            return valid.isEmpty ? nil : valid.sorted()
        }
    }
}
