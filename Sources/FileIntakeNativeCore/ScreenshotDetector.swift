import Foundation

public enum ScreenshotKind: String, Codable, CaseIterable, Hashable, Sendable {
    case image
    case screenRecording
}

public struct ScreenshotInfo: Codable, Hashable, Sendable {
    public let kind: ScreenshotKind
    public let capturedAt: Date?
    public let matchedPattern: String

    public init(kind: ScreenshotKind, capturedAt: Date?, matchedPattern: String) {
        self.kind = kind
        self.capturedAt = capturedAt
        self.matchedPattern = matchedPattern
    }
}

public enum ScreenshotDetector {
    private static let screenshotNamePatterns = [
        "screenshot",
        "screen shot",
        "clean shot",
        "cleanshot",
        "capture d'ecran",
        "capture d ecran",
        "capture decran"
    ]

    private static let recordingNamePatterns = [
        "screen recording",
        "screen-recording",
        "screen_recording"
    ]

    public static func isScreenshot(url: URL) -> Bool {
        detect(url: url) != nil
    }

    public static func detect(url: URL) -> ScreenshotInfo? {
        detect(fileName: url.lastPathComponent)
    }

    public static func detect(fileName: String) -> ScreenshotInfo? {
        let lowerName = fileName.lowercased()
        let ext = FileTypeRules.compoundExtension(forFileName: fileName)

        if FileTypeRules.imageExtensions.contains(ext),
           let match = screenshotNamePatterns.first(where: { lowerName.contains($0) }) {
            return ScreenshotInfo(kind: .image, capturedAt: capturedDate(from: fileName), matchedPattern: match)
        }

        if FileTypeRules.videoExtensions.contains(ext),
           let match = recordingNamePatterns.first(where: { lowerName.contains($0) }) {
            return ScreenshotInfo(kind: .screenRecording, capturedAt: capturedDate(from: fileName), matchedPattern: match)
        }

        return nil
    }

    public static func capturedDate(from fileName: String) -> Date? {
        if let date = dateFromAppleScreenshotName(fileName) {
            return date
        }
        if let date = dateFromISODatePrefix(fileName) {
            return date
        }
        return nil
    }

    private static func dateFromAppleScreenshotName(_ fileName: String) -> Date? {
        let pattern = #"(\d{4})[-.](\d{2})[-.](\d{2})\s+at\s+(\d{1,2})[.\-:](\d{2})(?:[.\-:](\d{2}))?\s*(AM|PM|am|pm)?"#
        guard let match = firstRegexMatch(pattern: pattern, in: fileName), match.count >= 6 else {
            return nil
        }

        guard
            let year = Int(match[1]),
            let month = Int(match[2]),
            let day = Int(match[3]),
            var hour = Int(match[4]),
            let minute = Int(match[5])
        else {
            return nil
        }

        let second = match.count > 6 ? Int(match[6]) ?? 0 : 0
        if match.count > 7 {
            let meridiem = match[7].uppercased()
            if meridiem == "PM", hour < 12 {
                hour += 12
            } else if meridiem == "AM", hour == 12 {
                hour = 0
            }
        }

        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return components.date
    }

    private static func dateFromISODatePrefix(_ fileName: String) -> Date? {
        let pattern = #"(\d{4})-(\d{2})-(\d{2})"#
        guard let match = firstRegexMatch(pattern: pattern, in: fileName), match.count >= 4 else {
            return nil
        }

        guard
            let year = Int(match[1]),
            let month = Int(match[2]),
            let day = Int(match[3])
        else {
            return nil
        }

        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.year = year
        components.month = month
        components.day = day
        return components.date
    }

    private static func firstRegexMatch(pattern: String, in value: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }

        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        guard let match = regex.firstMatch(in: value, options: [], range: range) else {
            return nil
        }

        return (0..<match.numberOfRanges).map { index in
            let matchRange = match.range(at: index)
            guard let swiftRange = Range(matchRange, in: value) else { return "" }
            return String(value[swiftRange])
        }
    }
}
