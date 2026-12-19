import Foundation

public struct RenameSuggestionOptions: Hashable, Sendable {
    public var maxStemLength: Int
    public var maxTagCount: Int
    public var includeTags: Bool

    public init(maxStemLength: Int = 80, maxTagCount: Int = 4, includeTags: Bool = true) {
        self.maxStemLength = maxStemLength
        self.maxTagCount = maxTagCount
        self.includeTags = includeTags
    }

    public static let `default` = RenameSuggestionOptions()
}

public enum RenameSuggester {
    public static func safeFileName(_ proposedName: String, fallbackExtension: String? = nil) -> String {
        let fallbackExtension = fallbackExtension?
            .trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines))
            .lowercased()

        let invalidCharacters = CharacterSet(charactersIn: "/:")
            .union(.controlCharacters)
            .union(.newlines)

        let pieces = proposedName
            .components(separatedBy: invalidCharacters)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var safeName = pieces.joined(separator: "-")
        if safeName.isEmpty {
            safeName = "untitled"
        }

        safeName = String(safeName.prefix(240)).trimmingCharacters(in: .whitespacesAndNewlines)
        if safeName == "." || safeName == ".." || safeName.isEmpty {
            safeName = "untitled"
        }

        let currentExtension = URL(fileURLWithPath: safeName).pathExtension
        if currentExtension.isEmpty, let fallbackExtension, !fallbackExtension.isEmpty {
            safeName += ".\(fallbackExtension)"
        }

        return safeName
    }

    public static func suggestedName(
        for record: FileRecord,
        options: RenameSuggestionOptions = .default
    ) -> String {
        suggestedName(
            fileName: record.name,
            category: record.category,
            modifiedAt: record.modifiedAt,
            screenshot: ScreenshotDetector.detect(fileName: record.name),
            tags: record.tags,
            options: options
        )
    }

    public static func suggestedName(
        fileName: String,
        category: FileCategory,
        modifiedAt: Date?,
        screenshot: ScreenshotInfo?,
        tags: [String] = [],
        options: RenameSuggestionOptions = .default,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> String {
        let suffix = FileTypeRules.compoundExtension(forFileName: fileName)
        let date = screenshot?.capturedAt ?? modifiedAt ?? Date()
        let day = isoDayString(for: date, calendar: calendar)
        let rawStem = suggestedStem(fileName: fileName, category: category, screenshot: screenshot)
        let stem = FileTypeRules.slugify(rawStem, maxLength: options.maxStemLength)

        let tagPart: String
        if options.includeTags {
            let usableTags = FileTypeRules
                .uniqueSlugTags(tags, maxCount: options.maxTagCount)
                .filter { $0 != stem && $0 != category.rawValue }
            tagPart = usableTags.isEmpty ? "" : "__\(usableTags.joined(separator: "-"))"
        } else {
            tagPart = ""
        }

        return "\(day)__\(stem)\(tagPart)\(suffix)"
    }

    private static func suggestedStem(fileName: String, category: FileCategory, screenshot: ScreenshotInfo?) -> String {
        if let screenshot {
            switch screenshot.kind {
            case .image:
                return "screenshot"
            case .screenRecording:
                return "screen-recording"
            }
        }

        let stem = FileTypeRules.stemWithoutExtension(forFileName: fileName)
        if stem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return category.rawValue
        }
        return stem
    }

    private static func isoDayString(for date: Date, calendar: Calendar) -> String {
        var calendar = calendar
        calendar.timeZone = .current

        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}
