import Foundation

public struct ScreenshotRenameSuggestion: Equatable {
    public var originalURL: URL
    public var suggestedFileName: String
    public var destinationURL: URL

    public init(
        originalURL: URL,
        suggestedFileName: String,
        destinationURL: URL
    ) {
        self.originalURL = originalURL
        self.suggestedFileName = suggestedFileName
        self.destinationURL = destinationURL
    }
}

public struct ScreenshotRenameHelper {
    public var fileManager: FileManager
    public var calendar: Calendar

    public init(
        fileManager: FileManager = .default,
        calendar: Calendar = .current
    ) {
        self.fileManager = fileManager
        self.calendar = calendar
    }

    public func isLikelyScreenshot(_ url: URL) -> Bool {
        Self.isLikelyScreenshotName(url.deletingPathExtension().lastPathComponent)
    }

    public static func isLikelyScreenshotName(_ name: String) -> Bool {
        let lowercaseName = name.lowercased()
        return lowercaseName.contains("screenshot") ||
            lowercaseName.contains("screen shot") ||
            lowercaseName.contains("cleanshot") ||
            lowercaseName.contains("clean shot")
    }

    public func suggestedFileName(
        for url: URL,
        descriptor: String? = nil,
        captureDate: Date? = nil,
        fallbackDate: Date = Date(),
        requireScreenshotName: Bool = true
    ) throws -> String? {
        try suggestedRename(
            for: url,
            descriptor: descriptor,
            captureDate: captureDate,
            fallbackDate: fallbackDate,
            requireScreenshotName: requireScreenshotName
        )?.suggestedFileName
    }

    public func suggestedRename(
        for url: URL,
        descriptor: String? = nil,
        captureDate: Date? = nil,
        fallbackDate: Date = Date(),
        requireScreenshotName: Bool = true
    ) throws -> ScreenshotRenameSuggestion? {
        try validateFileURL(url)

        if requireScreenshotName && !isLikelyScreenshot(url) {
            return nil
        }

        let date = captureDate ?? parsedDate(from: url) ?? inferredDate(for: url) ?? fallbackDate
        let dateText = formattedDate(date)
        let cleanDescriptor = descriptor.map {
            FileNameSanitizer.sanitizedFileStem($0)
        } ?? ""

        var stem = "Screenshot \(dateText)"
        if !cleanDescriptor.isEmpty {
            stem += " - \(cleanDescriptor)"
        }

        let cleanStem = FileNameSanitizer.sanitizedFileStem(
            stem,
            fallback: "Screenshot \(dateText)"
        )
        let fileExtension = url.pathExtension.lowercased()
        let proposedName = fileExtension.isEmpty ? cleanStem : "\(cleanStem).\(fileExtension)"
        let destinationURL = try FileRenameHelper(fileManager: fileManager)
            .uniqueDestinationURL(for: url, proposedFileName: proposedName)

        return ScreenshotRenameSuggestion(
            originalURL: url,
            suggestedFileName: destinationURL.lastPathComponent,
            destinationURL: destinationURL
        )
    }

    private func parsedDate(from url: URL) -> Date? {
        parsedDate(fromName: url.deletingPathExtension().lastPathComponent)
    }

    private func parsedDate(fromName name: String) -> Date? {
        let nsName = name as NSString
        let fullRange = NSRange(location: 0, length: nsName.length)
        guard let match = Self.screenshotDateExpression.firstMatch(
            in: name,
            options: [],
            range: fullRange
        ) else {
            return nil
        }

        func string(at index: Int) -> String? {
            let range = match.range(at: index)
            guard range.location != NSNotFound else {
                return nil
            }
            return nsName.substring(with: range)
        }

        guard let year = string(at: 1).flatMap(Int.init),
              let month = string(at: 2).flatMap(Int.init),
              let day = string(at: 3).flatMap(Int.init) else {
            return nil
        }

        var hour = string(at: 4).flatMap(Int.init) ?? 0
        let minute = string(at: 5).flatMap(Int.init) ?? 0
        let second = string(at: 6).flatMap(Int.init) ?? 0

        if let meridiem = string(at: 7)?.uppercased() {
            if meridiem == "PM" && hour < 12 {
                hour += 12
            } else if meridiem == "AM" && hour == 12 {
                hour = 0
            }
        }

        var components = DateComponents()
        components.calendar = calendar
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second

        return calendar.date(from: components)
    }

    private func inferredDate(for url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [
            .creationDateKey,
            .contentModificationDateKey
        ])
        return values?.creationDate ?? values?.contentModificationDate
    }

    private func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return formatter.string(from: date)
    }

    private static let screenshotDateExpression: NSRegularExpression = {
        let pattern = #"(?i)(?:screen shot|screenshot|cleanshot|clean shot)\s+(\d{4})[-.](\d{1,2})[-.](\d{1,2})(?:\s+(?:at\s+)?(\d{1,2})[.:](\d{2})(?:[.:](\d{2}))?\s*(AM|PM)?)?"#
        return try! NSRegularExpression(pattern: pattern, options: [])
    }()
}
