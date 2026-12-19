import FileIntakeNativeCore
import SwiftUI

struct SavedScansView: View {
    let store: SavedScanStore
    @Binding var savedIDs: Set<UUID>
    let open: (SavedScan) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var scans: [SavedScanInfo] = []
    @State private var pending: SavedScanInfo?
    @State private var busy = true
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Saved Scans").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.controlSize(.large)
            if scans.isEmpty {
                if busy {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView(errorMessage == nil ? "No saved scans" : "Scans unavailable",
                                           systemImage: "clock.arrow.circlepath")
                }
            } else {
                List(scans) { info in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: info.scope.path).font(.headline)
                                .lineLimit(1).truncationMode(.middle).help(info.scope.path)
                            Text("\(info.finished.formatted(date: .abbreviated, time: .standard)) · \(info.files) files")
                                .foregroundStyle(.secondary).font(.callout)
                        }
                        Spacer()
                        Text(info.bytes.tidyHumanSize).monospacedDigit().fixedSize()
                        Button("Open") { load(info.id) }.buttonStyle(.bordered)
                        Button { pending = info } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("Remove saved scan").accessibilityLabel("Remove saved scan")
                    }.padding(.vertical, 6)
                }.listStyle(.inset)
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
        }
        .padding(20)
        .frame(width: 620, height: 400)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .task {
            defer { busy = false }
            do {
                let storage = store
                scans = try await Task.detached(priority: .userInitiated) { try storage.list() }.value
                savedIDs = Set(scans.map(\.id))
            } catch { errorMessage = error.localizedDescription }
        }
        .alert("Remove saved scan?", isPresented: Binding(get: { pending != nil },
                                                          set: { if !$0 { pending = nil } }), presenting: pending) { info in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { remove(info.id) }
        } message: { info in
            Text("Only the saved report for \(info.scope.path) will be removed. The scanned files will not change.")
        }
    }

    private func load(_ id: UUID) {
        busy = true
        let storage = store
        Task {
            defer { busy = false }
            do {
                let scan = try await Task.detached(priority: .userInitiated) { try storage.load(id) }.value
                open(scan)
                dismiss()
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func remove(_ id: UUID) {
        busy = true
        let storage = store
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .userInitiated) { try storage.remove(id) }.value
                scans.removeAll { $0.id == id }
                savedIDs.remove(id)
                errorMessage = nil
            } catch { errorMessage = error.localizedDescription }
        }
    }
}
