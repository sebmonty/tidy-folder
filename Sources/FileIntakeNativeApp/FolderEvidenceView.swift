import FileIntakeNativeCore
import SwiftUI

struct FolderEvidenceView: View {
    let row: FolderFootprint

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 3) {
                        metric("Last file change", date(row.latestModified))
                        metric("Last recorded file access", date(row.latestAccessed))
                        note("Newest times among files scanned here and in subfolders. Access can go unrecorded or come from background activity.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 3) {
                        metric("Not modified in 180 days", size(row.olderBytes))
                        if row.rebuildReviewBytes > 0 {
                            metric("Dependencies and builds", size(row.rebuildReviewBytes))
                        } else if row.downloadPackageBytes > 0 {
                            metric("Old download packages", size(row.downloadPackageBytes))
                        }
                        note("These sizes can overlap. Older files may still be valuable.")
                        if row.skipped > 0 {
                            Text("Partial coverage: \(row.skipped) skipped.")
                                .font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider()
                if row.frames.count > 0 {
                    Text("Possible render frames: \(size(row.frames.bytes)) in \(row.frames.count) numbered PNGs, including \(size(row.frames.hardLinkedBytes)) with multiple links.")
                        .fontWeight(.medium)
                    note("Check the scene, assets and final video before archiving older versions. Another path may still use the same frames.")
                }
                if let advice = row.advice {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: advice.category).fontWeight(.semibold)
                        Text(verbatim: advice.reason)
                        detail("Next step", advice.nextStep)
                        detail("Recovery", advice.recovery)
                    }
                } else if row.rebuildReviewBytes > 0 {
                    Text("Start with Cleanup Candidates inside this folder. Check dependencies and build output before touching source files. Verify a clean rebuild first.")
                } else if row.hasProjectMarker {
                    Text("Project markers found. Review unpublished work, ignored assets and backups before considering a private GitHub repository.")
                } else if row.olderBytes > 0 {
                    Text("Explore older files individually. Check what still matters and verify a separate archive before removing any original.")
                } else if row.frames.count == 0 && row.skipped == 0 {
                    Text("No files with allocated space were observed unchanged for 180 days. Check active work before making changes.")
                }
            }
            .font(.callout)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
            .textSelection(.enabled)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 200)
        .id(row.url)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: label)
            Spacer(minLength: 0)
            Text(verbatim: value).monospacedDigit().multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text).font(.caption).foregroundStyle(.secondary)
    }

    private func detail(_ label: String, _ value: String) -> some View {
        Text("\(Text(verbatim: label).fontWeight(.medium)): \(value)")
    }

    private func date(_ value: Date?) -> String {
        value?.formatted(date: .abbreviated, time: .shortened) ?? "Not recorded"
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
