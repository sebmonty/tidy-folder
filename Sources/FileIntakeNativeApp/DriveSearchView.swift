import AppKit
import FileIntakeNativeCore
import SwiftUI

struct DriveSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var inventory: StorageVolumeModel
    @FocusState private var filenameFocused: Bool
    @State private var selected: URL?
    @State private var query = ""
    @State private var progress: DriveSearchProgress?
    @State private var worker: Task<Void, Never>?
    @State private var status = "Ready"
    @State private var generation = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Search drives").font(.title2.bold())
                Spacer()
                Button("Done") { stop(); dismiss() }
            }
            Picker("Search in", selection: $selected) {
                Text("All listed drives").tag(nil as URL?)
                ForEach(inventory.volumes, id: \.id) { volume in
                    Text(volume.name).tag(Optional(volume.url))
                }
            }.disabled(worker != nil)
            HStack {
                TextField("Filename contains", text: $query).onSubmit { start() }
                    .focused($filenameFocused)
                    .disabled(worker != nil)
                if worker != nil { Button("Cancel") { stop() } }
                else {
                    Button("Search") { start() }
                        .disabled(needle.isEmpty || inventory.volumes.isEmpty)
                }
            }
            Text("macOS permissions may hide files or prevent access to folders.")
                .font(.callout).foregroundStyle(.secondary)
            if worker != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Searching filenames…")
                }
            }
            if let progress {
                Text("\(status) · \(progress.visited) examined · \(progress.matches) matches · \(progress.skipped) inaccessible or skipped · \(progress.boundaries) volume boundaries")
                    .font(.caption).monospacedDigit()
                if progress.matches > progress.paths.count {
                    Text("Showing the first \(progress.paths.count) matches.").font(.caption)
                }
                if progress.paths.isEmpty && status == "Finished" {
                    Text("No matches in the locations searched.")
                }
                List(progress.paths, id: \.self) { url in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(verbatim: url.lastPathComponent)
                            Text(verbatim: url.path).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(url.path)
                        }
                        Spacer()
                        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                            Image(systemName: "magnifyingglass")
                        }.help("Reveal in Finder").accessibilityLabel("Reveal in Finder")
                    }
                }
            } else {
                if worker == nil {
                    Text(inventory.volumes.isEmpty ? (inventory.reading ? "Loading drives…" : "No drives available.") : status)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .padding(20).frame(minWidth: 620, minHeight: 420)
        .onAppear { filenameFocused = true }
        .onChange(of: query) { reset() }
        .onChange(of: selected) { reset() }
        .onChange(of: inventory.volumes.map(\.url)) { _, urls in
            if let selected, !urls.contains(selected) {
                self.selected = nil
            }
            if selected == nil { reset() }
        }
        .onDisappear { stop() }
    }

    private var needle: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func start() {
        let term = needle
        guard worker == nil, !term.isEmpty else { return }
        let roots = DriveSearch.orderedRoots(selected.map { [$0] } ?? inventory.volumes.map(\.url))
        guard !roots.isEmpty else { return }
        let id = UUID()
        generation = id
        progress = nil
        status = "Searching"
        let (stream, sink) = AsyncStream<DriveSearchProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let scan = Task.detached(priority: .utility) { [roots] in
            DriveSearch.walk(roots: roots, query: term, cancelled: { Task.isCancelled }) { sink.yield($0) }
            sink.finish()
        }
        worker = Task { @MainActor in
            await withTaskCancellationHandler {
                for await update in stream {
                    guard generation == id, !Task.isCancelled else { return }
                    progress = update
                }
                if generation == id { status = "Finished"; worker = nil }
            } onCancel: { scan.cancel() }
        }
    }

    private func stop() {
        generation = UUID()
        worker?.cancel()
        worker = nil
        status = "Cancelled"
    }

    private func reset() {
        stop()
        progress = nil
        status = "Ready"
    }
}
