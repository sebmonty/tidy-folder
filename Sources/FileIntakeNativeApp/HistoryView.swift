import FileIntakeNativeActions
import FileIntakeNativeCore
import Foundation
import SwiftUI

struct HistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var history: ActivityHistory?
    @State private var query = ""
    @State private var refresh = UUID()
    @State private var pending: FileActionLedgerEntry?
    @State private var errorMessage: String?
    @State private var restoring = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("Activity History", systemImage: "clock.arrow.circlepath").font(.title2.bold())
                Spacer()
                Button {
                    errorMessage = nil
                    refresh = UUID()
                } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh history")
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TextField("Search paths, actions or outcomes", text: $query)
                .textFieldStyle(.roundedBorder)
            if let history {
                if history.unreadableCount > 0 {
                    Label("Unreadable history files or rows: \(history.unreadableCount)", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
                let entries = history.search(query)
                if entries.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "No activity yet" : "No matches", systemImage: "clock")
                } else {
                    List(entries) { entry in
                        HistoryRow(entry: entry) { pending = entry }
                    }
                    .listStyle(.inset)
                    .id(refresh)
                }
            } else if errorMessage != nil {
                ContentUnavailableView("History unavailable", systemImage: "exclamationmark.triangle")
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .padding(20)
        .frame(minWidth: 580, idealWidth: 700, minHeight: 380, idealHeight: 540)
        .disabled(restoring)
        .interactiveDismissDisabled(restoring)
        .task(id: refresh) {
            do {
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try FileActionStore().loadHistory()
                }.value
                try Task.checkCancellation()
                history = loaded
            } catch is CancellationError {
            } catch { errorMessage = error.localizedDescription }
        }
        .alert("Restore from Trash?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { entry in
            Button("Cancel", role: .cancel) {}
            Button("Restore") { restore(entry.id) }
        } message: { entry in
            Text("Return the item to \(entry.originalPath)? Existing items will not be replaced.")
        }
    }

    private func restore(_ id: UUID) {
        restoring = true
        errorMessage = nil
        Task {
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try FileActionStore().restore(entryID: id)
                }.value
            } catch { errorMessage = error.localizedDescription }
            restoring = false
            refresh = UUID()
        }
    }
}

private struct HistoryRow: View {
    let entry: FileActionLedgerEntry
    let requestRestore: () -> Void
    @State private var available = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(entry.title).font(.headline)
                Text(entry.outcome?.rawValue.capitalized ?? "Legacy record")
                    .foregroundStyle(entry.outcome == .unknown || entry.outcome == .failed ? Color.orange : Color.secondary)
                Spacer()
                Text(entry.date.formatted(date: .abbreviated, time: .standard)).foregroundStyle(.secondary)
            }
            Group {
                Text(entry.originalPath)
                if let destination = entry.resultingPath {
                    Label(destination, systemImage: "arrow.turn.down.right")
                }
                if let note = entry.note { Text(note) }
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            if let size = entry.sizeBytes { Text("Logical size: \(size.tidyHumanSize)") }
            if let allocated = entry.allocatedBytes { Text("Allocated: \(allocated.tidyHumanSize)") }
            if let delta = entry.observedFreeSpaceChange {
                Text("Observed free space change: \(delta > 0 ? "+" : "")\(delta.tidyHumanSize)")
            }
            if entry.kind == .moveToTrash && entry.outcome == .confirmed {
                if available {
                    Button("Restore…", action: requestRestore)
                } else {
                    Text("Restore unavailable").foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 7)
        .task(id: entry.id) {
            guard entry.kind == .moveToTrash && entry.outcome == .confirmed else { return }
            let candidate = entry
            available = await Task.detached(priority: .utility) {
                (try? FileActionStore().canRestore(candidate)) == true
            }.value
        }
    }
}
