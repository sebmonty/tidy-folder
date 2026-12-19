import AppKit
import FileIntakeNativeActions
import FileIntakeNativeCore
import SwiftUI

struct ArchiveCopyView: View {
    let records: [FileRecord]
    let onVerified: (FileRecord, URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [FileRecord]?
    @State private var referenceDate = Date()
    @State private var minimumMiB = 100
    @State private var minimumDays = 180
    @State private var selection = Set<String>()
    @State private var destination: ArchiveCopyDestination?
    @State private var consent = false
    @State private var operation: Task<Void, Never>?
    @State private var progress = Progress(totalUnitCount: 1000)
    @State private var status = ""
    @State private var verified = Set<String>()
    @State private var failures: [String: String] = [:]

    var body: some View {
        let visible = (candidates ?? []).filter {
            ArchiveCopyPolicy.matches($0, minimumMiB: minimumMiB, minimumDays: minimumDays, now: referenceDate)
        }
        let chosen = visible.filter { selection.contains($0.id) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Archive copies").font(.title2.bold())
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button("Choose folder...", systemImage: "folder") { chooseFolder() }
                    Text(destination?.folder.path ?? "External drive or Google Drive for Desktop")
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
                HStack {
                    Picker("At least", selection: $minimumMiB) {
                        Text("No size filter").tag(0)
                        ForEach([10, 100, 500, 1024, 5120], id: \.self) { Text("\($0) MiB").tag($0) }
                    }
                    Picker("Or last modified", selection: $minimumDays) {
                        Text("No age filter").tag(0)
                        ForEach([30, 90, 180, 365, 730], id: \.self) { Text("\($0)+ days ago").tag($0) }
                    }
                }
                .onChange(of: minimumMiB) { resetSelection() }
                .onChange(of: minimumDays) { resetSelection() }

                List(visible) { record in
                    Toggle(isOn: Binding(get: { selection.contains(record.id) }, set: { included in
                        consent = false
                        if included { selection.insert(record.id) } else { selection.remove(record.id) }
                    })) {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(record.name).lineLimit(1).truncationMode(.middle)
                                Text(record.parentPath).foregroundStyle(.secondary).font(.caption)
                                    .lineLimit(1).truncationMode(.middle)
                                if let failure = failures[record.id] {
                                    Text(failure).font(.caption).foregroundStyle(.red)
                                }
                            }
                            Spacer()
                            if verified.contains(record.id) {
                                Label("Verified locally", systemImage: "checkmark.circle")
                            }
                            Text(record.modifiedAt, style: .date).foregroundStyle(.secondary)
                            Text(record.sizeBytes.tidyHumanSize).monospacedDigit().frame(width: 84, alignment: .trailing)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(verified.contains(record.id))
                    .help(record.path)
                }
                .overlay {
                    if candidates == nil { ProgressView("Checking local files...") }
                    else if visible.isEmpty { Text("No eligible files match these filters.").foregroundStyle(.secondary) }
                }
                HStack {
                    Button("Select all") {
                        selection = Set(visible.map(\.id)).subtracting(verified)
                        consent = false
                    }
                    Button("Clear") { resetSelection() }
                    Spacer()
                    Text("\(chosen.count) of \(visible.count) selected, \(chosen.reduce(Int64(0)) { $0 + $1.sizeBytes }.tidyHumanSize)")
                        .monospacedDigit()
                }
                Text("Originals stay in place. Existing names are skipped. SHA-256 verifies file contents locally only. Drive may sync immediately, even before verification. Cloud upload is not confirmed.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("I approve copying the selected files to this folder.", isOn: $consent)
                    .disabled(chosen.isEmpty || destination == nil)
            }
            .disabled(operation != nil)
            if operation != nil { ProgressView(progress).progressViewStyle(.linear) }
            HStack {
                Text(status).lineLimit(2).truncationMode(.middle).help(status)
                Spacer()
                if let operation {
                    Button("Stop", role: .cancel) { operation.cancel() }
                } else {
                    Button("Close", role: .cancel) { dismiss() }
                    Button("Copy and verify") {
                        if let destination { start(chosen, to: destination) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!consent || chosen.isEmpty || destination == nil)
                }
            }
        }
        .padding(20)
        .frame(width: 650, height: 540)
        .interactiveDismissDisabled(operation != nil)
        .onDisappear { operation?.cancel() }
        .task {
            guard candidates == nil else { return }
            let records = records
            let worker = Task.detached(priority: .utility) {
                var eligible = [FileRecord]()
                for record in records {
                    if Task.isCancelled { break }
                    if ArchiveCopyPolicy.permits(record), ArchiveCopyService.isLocal(record) {
                        eligible.append(record)
                    }
                }
                return eligible
            }
            let eligible = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { candidates = eligible }
        }
    }

    private func resetSelection() {
        selection.removeAll()
        consent = false
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.message = "Choose a folder on an external drive or in Google Drive for Desktop."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        consent = false
        destination = nil
        status = ""
        do { destination = try .selected(url) }
        catch { status = error.localizedDescription }
    }

    private func start(_ files: [FileRecord], to folder: ArchiveCopyDestination) {
        guard operation == nil, consent, !files.isEmpty else { return }
        consent = false
        operation = Task { @MainActor in
            var completed = 0
            var failed = 0
            for (index, file) in files.enumerated() {
                if Task.isCancelled { break }
                status = "\(index + 1) of \(files.count): \(file.name)"
                let meter = Progress(totalUnitCount: 1000)
                progress = meter
                let worker = Task.detached(priority: .utility) {
                    let service = try ArchiveCopyService(store: FileActionStore())
                    return try service.copy(file, to: folder) { meter.completedUnitCount = Int64($0 * 1000) }
                }
                do {
                    let url = try await withTaskCancellationHandler {
                        try await worker.value
                    } onCancel: { worker.cancel() }
                    verified.insert(file.id)
                    selection.remove(file.id)
                    failures[file.id] = nil
                    completed += 1
                    onVerified(file, url)
                } catch is CancellationError {
                    break
                } catch {
                    failures[file.id] = error.localizedDescription
                    failed += 1
                }
            }
            status = (Task.isCancelled ? "Stopped. " : "") + "\(completed) verified locally, \(failed) skipped or failed."
            operation = nil
        }
    }
}
