import Foundation

public enum FileTypeRules {
    public static let documentExtensions: Set<String> = [
        ".pdf", ".doc", ".docx", ".odt", ".rtf", ".txt", ".md", ".pages", ".key", ".ppt", ".pptx"
    ]

    public static let imageExtensions: Set<String> = [
        ".png", ".jpg", ".jpeg", ".gif", ".webp", ".heic", ".tif", ".tiff", ".svg"
    ]

    public static let videoExtensions: Set<String> = [
        ".mp4", ".mov", ".m4v", ".avi", ".mkv", ".webm", ".wmv"
    ]

    public static let audioExtensions: Set<String> = [
        ".mp3", ".wav", ".m4a", ".aac", ".aiff", ".flac", ".ogg"
    ]

    public static let archiveExtensions: Set<String> = [
        ".zip", ".rar", ".7z", ".tar", ".gz", ".tgz", ".bz2", ".xz", ".tar.gz", ".tar.bz2", ".tar.xz"
    ]

    public static let installerExtensions: Set<String> = [
        ".dmg", ".pkg", ".app", ".msi", ".exe"
    ]

    public static let dataExtensions: Set<String> = [
        ".csv", ".tsv", ".json", ".jsonl", ".xlsx", ".xls", ".sqlite", ".db", ".parquet"
    ]

    public static let skippedExtensions: Set<String> = [
        ".crdownload", ".download", ".part", ".partial", ".tmp", ".opdownload", ".icloud"
    ]

    public static let compoundExtensions: [String] = [
        ".tar.gz", ".tar.bz2", ".tar.xz"
    ]

    public static let codeMarkers: Set<String> = [
        "package.json", "pyproject.toml", "requirements.txt", "Cargo.toml", "go.mod",
        "composer.json", "Gemfile", "Makefile", ".git", "Package.swift"
    ]

    public static func normalizedExtension(for url: URL) -> String {
        compoundExtension(forFileName: url.lastPathComponent)
    }

    public static func compoundExtension(forFileName fileName: String) -> String {
        let lowerName = fileName.lowercased()
        for suffix in compoundExtensions where lowerName.hasSuffix(suffix) {
            return suffix
        }

        let pathExtension = URL(fileURLWithPath: fileName).pathExtension
        return pathExtension.isEmpty ? "" : ".\(pathExtension.lowercased())"
    }

    public static func stemWithoutExtension(forFileName fileName: String) -> String {
        let suffix = compoundExtension(forFileName: fileName)
        guard !suffix.isEmpty, fileName.lowercased().hasSuffix(suffix) else {
            return URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        }

        return String(fileName.dropLast(suffix.count))
    }

    public static func slugify(_ value: String, maxLength: Int = 80) -> String {
        let folded = value
            .folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()

        var result = ""
        var previousWasSeparator = false

        for scalar in folded.unicodeScalars {
            let value = scalar.value
            let isASCIIAlphaNumeric = (48...57).contains(value) || (97...122).contains(value)

            if isASCIIAlphaNumeric {
                result.unicodeScalars.append(scalar)
                previousWasSeparator = false
            } else if !previousWasSeparator {
                result.append("-")
                previousWasSeparator = true
            }
        }

        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let limited = String(trimmed.prefix(maxLength)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return limited.isEmpty ? "untitled" : limited
    }

    public static func uniqueSlugTags(_ tags: [String], maxCount: Int = 4) -> [String] {
        var result: [String] = []
        for tag in tags {
            let slug = slugify(tag, maxLength: 28)
            guard slug != "untitled", !result.contains(slug) else { continue }
            result.append(slug)
            if result.count == maxCount {
                break
            }
        }
        return result
    }

    public static func humanReadableSize(_ byteCount: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }

    public static func isGenericName(_ fileName: String) -> Bool {
        let lowerName = fileName.lowercased()
        return ["untitled", "copy", "download", "temp", "tmp"].contains { lowerName.contains($0) }
    }

    public static func looksImportantByName(_ fileName: String) -> Bool {
        let lowerName = fileName.lowercased()
        return ["invoice", "receipt", "statement", "contract", "board meeting"].contains { lowerName.contains($0) }
    }
}
