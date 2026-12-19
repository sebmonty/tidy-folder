import Foundation

public struct FileClassification: Codable, Hashable, Sendable {
    public var category: FileCategory
    public var valueLevel: ValueLevel
    public var suggestedAction: SuggestedAction
    public var confidence: Double
    public var tags: [String]
    public var reasons: [String]

    public init(
        category: FileCategory,
        valueLevel: ValueLevel,
        suggestedAction: SuggestedAction,
        confidence: Double,
        tags: [String] = [],
        reasons: [String] = []
    ) {
        self.category = category
        self.valueLevel = valueLevel
        self.suggestedAction = suggestedAction
        self.confidence = confidence
        self.tags = tags
        self.reasons = reasons
    }
}

public enum FileClassifier {
    private static let sourceExtensions: Set<String> = [
        ".swift", ".m", ".mm", ".h", ".c", ".cc", ".cpp", ".hpp", ".rs", ".go", ".java",
        ".kt", ".cs", ".py", ".rb", ".php", ".js", ".jsx", ".ts", ".tsx", ".sh", ".zsh"
    ]

    public static func classify(
        url: URL,
        isDirectory: Bool,
        sizeBytes: Int64,
        screenshot: ScreenshotInfo?,
        options: ScanOptions = ScanOptions(),
        fileManager: FileManager = .default
    ) -> FileClassification {
        let fileName = url.lastPathComponent
        let lowerName = fileName.lowercased()
        let ext = FileTypeRules.normalizedExtension(for: url)

        var category = FileCategory.other
        var valueLevel = ValueLevel.ordinary
        var action = SuggestedAction.keep
        var confidence = 0.55
        var reasons: [String] = []
        var tags: [String] = []

        if isDirectory && looksLikeSkillDirectory(url, fileManager: fileManager) {
            category = .document
            valueLevel = .neverDelete
            action = .protect
            confidence = 0.90
            reasons.append("folder looks like a skill directory")
            tags.append("skill")
        } else if looksLikeCodebase(url: url, isDirectory: isDirectory, fileManager: fileManager) {
            category = .code
            valueLevel = .neverDelete
            action = .protect
            confidence = 0.90
            if isDirectory, let marker = FileTypeRules.codeMarkers.sorted().first(where: {
                fileManager.fileExists(atPath: url.appendingPathComponent($0, isDirectory: false).path)
            }) {
                reasons.append("Project marker: \(marker)")
            } else {
                reasons.append("Name or extension suggests source code")
            }
            tags.append("code")
        } else if looksLikeSkillFile(fileName: fileName, ext: ext) {
            category = .document
            valueLevel = .neverDelete
            action = .protect
            confidence = 0.90
            reasons.append("name looks like a skill or prompt file")
            tags.append("skill")
        } else if screenshot != nil {
            category = .screenshot
            valueLevel = .likelyValuable
            action = options.suggestScreenshotNames ? .rename : .keep
            confidence = 0.86
            reasons.append("filename looks like a screenshot")
            tags.append("screenshot")
        } else if FileTypeRules.installerExtensions.contains(ext) {
            category = .installer
            valueLevel = .ordinary
            action = .review
            confidence = 0.86
            reasons.append("installer files are often disposable after installation")
            tags.append("installer")
        } else if FileTypeRules.videoExtensions.contains(ext) {
            category = .video
            valueLevel = .likelyValuable
            confidence = 0.84
            reasons.append("video extension")
            tags.append("video")
        } else if FileTypeRules.audioExtensions.contains(ext) {
            category = .audio
            valueLevel = .likelyValuable
            confidence = 0.84
            reasons.append("audio extension")
            tags.append("audio")
        } else if FileTypeRules.imageExtensions.contains(ext) {
            category = .image
            valueLevel = .likelyValuable
            confidence = 0.80
            reasons.append("image extension")
            tags.append("image")
        } else if FileTypeRules.documentExtensions.contains(ext) {
            category = .document
            valueLevel = ext == ".pdf" ? .valuable : .likelyValuable
            confidence = 0.78
            reasons.append("document extension")
            if ext == ".pdf" {
                tags.append("pdf")
            }
        } else if FileTypeRules.dataExtensions.contains(ext) {
            category = .data
            valueLevel = .likelyValuable
            confidence = 0.80
            reasons.append("data/export extension")
            tags.append("data")
        } else if FileTypeRules.archiveExtensions.contains(ext) {
            category = .archive
            valueLevel = .ordinary
            action = .review
            confidence = 0.76
            reasons.append("Compressed archive; extracted contents not verified")
            tags.append("archive")
        }

        if valueLevel != .neverDelete, FileTypeRules.looksImportantByName(lowerName) {
            category = .document
            valueLevel = .valuable
            action = action == .review ? .review : .keep
            confidence = max(confidence, 0.86)
            reasons.append("name suggests a valuable document")
            tags.append("important")
        }

        if FileTypeRules.isGenericName(lowerName), [.archive, .image, .other, .download].contains(category) {
            action = .review
            valueLevel = .ordinary
            reasons.append("generic name needs a human label")
        }

        if valueLevel != .neverDelete, sizeBytes >= Int64(500 * 1_024 * 1_024) {
            action = .review
            if valueLevel == .ordinary {
                valueLevel = .likelyValuable
            }
            reasons.append("large file (\(FileTypeRules.humanReadableSize(sizeBytes))) should be consciously kept")
            tags.append("large")
        } else if [.video, .audio].contains(category), sizeBytes >= Int64(100 * 1_024 * 1_024) {
            action = .review
            reasons.append("media file over \(FileTypeRules.humanReadableSize(Int64(100 * 1_024 * 1_024))) should be consciously kept")
            tags.append("large-media")
        }

        if reasons.isEmpty {
            reasons.append("no strong signal; keeping as other")
        }

        return FileClassification(
            category: category,
            valueLevel: valueLevel,
            suggestedAction: action,
            confidence: confidence,
            tags: FileTypeRules.uniqueSlugTags(tags, maxCount: 8),
            reasons: reasons
        )
    }

    public static func looksLikeSkillFile(fileName: String, ext: String? = nil) -> Bool {
        let ext = ext ?? FileTypeRules.compoundExtension(forFileName: fileName)
        let lowerName = fileName.lowercased()
        let stem = FileTypeRules.stemWithoutExtension(forFileName: fileName).lowercased()
        let instructionExtensions: Set<String> = [".md", ".txt", ".json", ".yaml", ".yml"]

        if lowerName == "skill.md" || stem == "skill" {
            return true
        }

        if lowerName.contains("skill"), instructionExtensions.contains(ext) {
            return true
        }

        return lowerName.contains("prompt") && [".md", ".txt"].contains(ext)
    }

    static func looksLikeSkillDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return ["skills", ".skills", "skill"].contains(name) || name.hasSuffix(".skill")
            || looksLikeSkillFile(fileName: name)
            || fileManager.fileExists(atPath: url.appendingPathComponent("SKILL.md", isDirectory: false).path)
    }

    public static func looksLikeCodebase(
        url: URL,
        isDirectory: Bool,
        fileManager: FileManager = .default
    ) -> Bool {
        let fileName = url.lastPathComponent.lowercased()
        let ext = FileTypeRules.normalizedExtension(for: url)

        if isDirectory {
            return FileTypeRules.codeMarkers.contains { marker in
                fileManager.fileExists(atPath: url.appendingPathComponent(marker, isDirectory: false).path)
            }
        }

        if sourceExtensions.contains(ext) || FileTypeRules.codeMarkers.contains(url.lastPathComponent)
            || ["package-lock.json", "pnpm-lock.yaml", "yarn.lock", "cargo.lock", "poetry.lock", "package.resolved"].contains(fileName) {
            return true
        }

        if FileTypeRules.archiveExtensions.contains(ext) {
            return ["source", "src", "repo", "github", "codebase"].contains { fileName.contains($0) }
        }

        return false
    }
}
