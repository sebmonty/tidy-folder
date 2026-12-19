import SwiftUI
import FileIntakeNativeActions
import FileIntakeNativeCore

struct SidebarUtilities: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var storage: StorageVolumeModel
    @State private var showsStorage = false
    @State private var showsSearch = false
    @State private var trashSheet: TrashSheet?
    @State private var emptyAfterDismiss = false

    private enum TrashSheet: Int, Identifiable {
        case preview, automationDenied
        var id: Self { self }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                showsSearch = true
            } label: {
                Label("Search Drives…", systemImage: "magnifyingglass")
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .sheet(isPresented: $showsSearch) { DriveSearchView() }

            Button {
                showsStorage.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "internaldrive")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Disk Space")
                        if let free = storage.volumes.first(where: { $0.isStartup })?.availableBytes {
                            Text("\(free.tidyHumanSize) free on startup disk")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Disk Space")
            .accessibilityValue(storage.volumes.first(where: { $0.isStartup })?.availableBytes.map { "\($0.tidyHumanSize) free" } ?? "Unavailable")
            .help("Show available space on mounted drives")
            .popover(isPresented: $showsStorage, arrowEdge: .trailing) {
                StorageVolumePopover(model: storage)
            }

            Button {
                trashSheet = .preview
            } label: {
                Label(model.isEmptyingTrash ? "Emptying Trash…" : "Empty Trash…", systemImage: "trash")
            }
            .disabled(model.isEmptyingTrash || model.isCleaningDuplicates || emptyAfterDismiss)
            .sheet(item: $trashSheet, onDismiss: trashSheetDismissed) { sheet in
                switch sheet {
                case .preview:
                    TrashConfirmationView(onCancel: { trashSheet = nil }, onConfirm: {
                        emptyAfterDismiss = true
                        trashSheet = nil
                    })
                case .automationDenied:
                    FinderAutomationHelp(wasDenied: true, onClose: { trashSheet = nil })
                }
            }
        }
        .buttonStyle(.borderless)
    }

    private func trashSheetDismissed() {
        // Wait for dismissal so an immediate Finder denial can present a new sheet.
        guard emptyAfterDismiss else { return }
        emptyAfterDismiss = false
        guard !model.isEmptyingTrash, !model.isCleaningDuplicates else { return }
        model.isEmptyingTrash = true
        Task { @MainActor in
            defer {
                model.isEmptyingTrash = false
                storage.refresh()
            }
            #if !FIXTURE_QA
            let note = "Finder Trash across mounted drives. Change in free space is for the startup disk only."
            let before = await startupFreeSpace()
            do {
                try model.store.recordFinderOutcome(.intent, beforeBytes: before, note: note)
            } catch {
                model.errorMessage = "No action taken. Cannot save the Trash receipt: \(error.localizedDescription)"
                return
            }
            #endif
            var outcome: ReceiptOutcome = .unknown
            do {
                #if FIXTURE_QA
                if ProcessInfo.processInfo.environment["TIDY_FIXTURE_TRASH_RESULT"] == "denied" {
                    throw FinderTrashError.automationDenied
                }
                model.scanStatus = "Fixture confirmation received. Trash was not changed."
                #else
                try await FinderTrashService().emptyTrash(confirmed: true)
                outcome = .confirmed
                model.scanStatus = "Finder emptied the Trash."
                #endif
            } catch FinderTrashError.automationDenied {
                model.scanStatus = "Finder permission was denied. Trash was not emptied."
                outcome = .failed
                trashSheet = .automationDenied
            } catch FinderTrashError.cancelled {
                outcome = .cancelled
                model.scanStatus = "Empty Trash cancelled."
            } catch {
                model.scanStatus = "Finder result unknown. Check Trash."
                model.errorMessage = error.localizedDescription
            }
            #if !FIXTURE_QA
            let after = await startupFreeSpace()
            do {
                try model.store.recordFinderOutcome(outcome, beforeBytes: before, afterBytes: after, note: note)
            } catch {
                model.errorMessage = "\(model.scanStatus) History update failed: \(error.localizedDescription)"
            }
            #endif
        }
    }

    private func startupFreeSpace() async -> Int64? {
        await Task.detached(priority: .utility) {
            StorageVolumeReader.read().first(where: { $0.isStartup })?.availableBytes
        }.value
    }
}
