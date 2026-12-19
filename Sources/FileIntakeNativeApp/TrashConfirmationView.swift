import FileIntakeNativeCore
import SwiftUI

struct TrashConfirmationView: View {
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @State private var counts: Counts?
    @State private var measurement: Task<Void, Never>?
    @State private var showsHelp = false

    var body: some View {
        VStack {
            if showsHelp {
                FinderAutomationHelp(onClose: { showsHelp = false })
            } else {
                preview
            }
        }
        .onAppear {
            measurement = Task {
                let result = await Counts.measure()
                guard !Task.isCancelled else { return }
                guard let result else { onCancel(); return }
                counts = result
            }
        }
        .onDisappear { stopMeasuring() }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(counts == nil ? "Trash preview" : counts?.verifiedEmpty == true ? "No items found in local Trash" : "Empty the Trash?")
                    .font(.title2.bold())
                Spacer()
                Button { showsHelp = true } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Finder Automation help")
                    .help("Finder Automation help")
            }
            if let counts {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Items found, including folder contents").font(.headline)
                    Text("Counts reflect readable locations at preview time.")
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent("Files", value: counts.files.formatted())
                    LabeledContent("Folders", value: counts.folders.formatted())
                    LabeledContent("Other items", value: counts.otherItems.formatted())
                    LabeledContent("Estimated disk allocation", value: counts.allocatedBytes.tidyHumanSize)
                }
                .monospacedDigit()

                if counts.skipped > 0 {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Partial preview: \(counts.skipped.formatted()) skipped").fontWeight(.semibold)
                            Text(counts.hasItems
                                 ? "Finder may also empty items this preview couldn't count."
                                 : "Zero items were counted, but Trash may not be empty. Finder may empty items not shown here.")
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !counts.verifiedEmpty {
                    Text("The size is an estimate, not a guarantee of how much space will be freed.")
                        .font(.callout).foregroundStyle(.secondary)
                    Text("Finder will permanently empty your Trash on all mounted drives, including files put there by other apps. This can't be undone.")
                    Text("This is a normal Finder empty, not a secure overwrite. Backups are not affected.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Counting Trash items on mounted drives...")
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.defaultAction)
                if let counts, !counts.verifiedEmpty {
                    Button("Yes, Empty Trash", role: .destructive, action: onConfirm)
                }
            }
        }
        .buttonStyle(.bordered)
        .padding(20)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onExitCommand(perform: cancel)
    }

    private func cancel() {
        stopMeasuring()
        onCancel()
    }

    private func stopMeasuring() {
        measurement?.cancel()
        measurement = nil
        counts = nil
    }

    private struct Counts: Sendable {
        let files, folders, otherItems, skipped: Int
        let allocatedBytes: Int64

        var hasItems: Bool { files > 0 || folders > 0 || otherItems > 0 }
        var verifiedEmpty: Bool { !hasItems && skipped == 0 }

        nonisolated static func measure() async -> Self? {
            let worker = Task.detached(priority: .utility) { await readCounts() }
            return await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
        }

        private nonisolated static func readCounts() async -> Self? {
            #if FIXTURE_QA
            let scenario = ProcessInfo.processInfo.environment["TIDY_FIXTURE_TRASH_PREVIEW"]
            do { try await Task.sleep(for: scenario == "slow" ? .seconds(10) : .milliseconds(150)) }
            catch { return nil }
            switch scenario {
            case "empty": return Self(files: 0, folders: 0, otherItems: 0, skipped: 0, allocatedBytes: 0)
            case "partial-zero": return Self(files: 0, folders: 0, otherItems: 0, skipped: 2, allocatedBytes: 0)
            default: return Self(files: 1_234, folders: 5, otherItems: 1,
                                 skipped: scenario == "partial" ? 2 : 0, allocatedBytes: 15_728_640)
            }
            #else
            let result = TrashPreview.measure(cancelled: { Task.isCancelled })
            guard !result.cancelled else { return nil }
            return Self(files: result.files, folders: result.folders, otherItems: result.otherItems,
                        skipped: result.skipped, allocatedBytes: result.allocatedBytes)
            #endif
        }
    }
}
