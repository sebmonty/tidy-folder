import AppKit
import FileIntakeNativeCore
import SwiftUI

struct LargestScanFilesView: View {
    let entries: [ScanInventoryEntry]
    var olderOnly = false
    var readOnly = false

    var body: some View {
        Text("Up to \(DriveFolderScan.fileResultLimit) files by allocated size, including files outside cleanup candidates. Size and access times do not establish that a file is disposable.")
            .font(.callout).foregroundStyle(.secondary)
        if entries.isEmpty {
            ContentUnavailableView(olderOnly ? "No measured files older than 180 days" : "No measured files", systemImage: "doc")
        } else {
            List(entries.indices, id: \.self) { index in
                let file = entries[index], url = URL(fileURLWithPath: file.path, isDirectory: false)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: file.path).lineLimit(1).truncationMode(.middle).help(file.path)
                        Text("Modified: \(date(file.modified))   ·   Recorded access: \(date(file.accessed))")
                            .help("Filesystem access may be stale or caused by software.")
                        if olderOnly {
                            Text(verbatim: nextStep(url)).fontWeight(.medium).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.font(.caption).textSelection(.enabled)
                    Spacer(minLength: 4)
                    if let bytes = file.allocatedBytes {
                        Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).monospacedDigit()
                    }
                    if !readOnly {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                            Image(systemName: "magnifyingglass")
                        }.buttonStyle(.borderless).accessibilityLabel("Reveal in Finder").help("Reveal in Finder")
                    }
                }.padding(.vertical, 2)
            }
        }
    }

    private func nextStep(_ url: URL) -> String {
        let parts = Set(url.pathComponents.map { $0.lowercased() })
        if !parts.isDisjoint(with: [".git", ".ssh", ".gnupg", "keychains"]) {
            return "Keep in place. Version history or credentials may be unique."
        }
        if !parts.isDisjoint(with: [".ollama", "blobs", "manifests"]) || url.pathExtension.lowercased() == "gguf" {
            return "Check shared model data in Local Models. Do not remove individual layers."
        }
        if !parts.isDisjoint(with: ["cloudstorage", "mobile documents", "dropbox", "onedrive"]) {
            return "Check sync status. Use the provider’s online-only option instead of deleting."
        }
        if !parts.isDisjoint(with: ["node_modules", ".venv", ".build", ".next", "deriveddata"]) {
            return "Review the whole dependency or build folder. Verify a clean rebuild before removal."
        }
        if !parts.isDisjoint(with: ["system", "library", "applications", "private"]) {
            return "Managed location. Review through the owning app or system settings."
        }
        let ext = FileTypeRules.normalizedExtension(for: url)
        if FileTypeRules.installerExtensions.contains(ext) {
            return "Installer: check the app is installed and this version is still available."
        }
        if FileTypeRules.videoExtensions.contains(ext) || FileTypeRules.audioExtensions.contains(ext) {
            return "Media: check project references and verify an external copy before moving the original."
        }
        return "Check for unique work and verify a backup. Age alone is not a reason to delete."
    }

    private func date(_ date: Date?) -> String {
        date?.formatted(date: .abbreviated, time: .omitted) ?? "Not recorded"
    }
}
