import AppKit
import FileIntakeNativeCore
import SwiftUI
import UniformTypeIdentifiers

struct FullDriveScanView: View {
    @EnvironmentObject private var inventory: StorageVolumeModel
    @EnvironmentObject private var model: FullDriveScanModel
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var failedReview = false
    @State private var selectedRow: URL?
    @State private var showParents = false
    @State private var olderFirst = true
    @State private var olderFilesOnly = false
    @State private var exporting = false
    @State private var showCoverage = false
    private struct ProjectRoot: Identifiable { let id: URL }
    @State private var projectRoot: ProjectRoot?
    @State private var showLibrary = false
    @State private var snapshot: FullDriveScanModel.Page?
    @State private var snapshotTab = FullDriveScanModel.Tab.largest
    @State private var saving = false

    private var store: SavedScanStore {
        SavedScanStore(directory: app.store.supportDirectory.appendingPathComponent("Saved Scans", isDirectory: true))
    }

    private var tab: FullDriveScanModel.Tab { snapshot == nil ? model.tab : snapshotTab }
    private var tabSelection: Binding<FullDriveScanModel.Tab> { snapshot == nil ? $model.tab : $snapshotTab }
    private var currentPage: FullDriveScanModel.Page? { snapshot ?? model.page }
    private var progress: DriveFolderProgress? { snapshot?.totals ?? model.progress }

    private var selectedVolume: StorageVolume? {
        inventory.volumes.first { $0.url.path == model.volume.path }
    }

    private var mounted: Bool { selectedVolume != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Text(snapshot == nil ? "Full Drive Scan" : "Saved Scan").font(.title2.bold())
                Spacer()
                if !model.isRunning {
                    Button("Saved Scans") { showLibrary = true }.disabled(saving)
                }
                Button("Done") { model.stop(); dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .controlSize(.large)
            .padding(.bottom, 4)
            if snapshot == nil {
                scanControls
            }
            HStack {
                if model.isRunning { ProgressView().controlSize(.small) }
                if let snapshot {
                    Text(snapshot.totals.skipped == 0 ? "Read-only snapshot" : "Partial snapshot").font(.headline)
                } else {
                    Text(model.status).font(.headline)
                }
                if let p = progress {
                    Text("\(p.folders) folders · \(p.files) files · \(p.skipped) skipped")
                        .monospacedDigit()
                }
                if let p = currentPage, !model.isRunning, p.totals.skipped > 0 {
                    Button { showCoverage.toggle() } label: { Image(systemName: "info.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Why entries were skipped")
                        .popover(isPresented: $showCoverage) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Scan coverage").font(.headline)
                                ForEach(p.report.skippedReasons.keys.sorted(), id: \.self) { reason in
                                    Text("\(reason): \(p.report.skippedReasons[reason] ?? 0)")
                                }
                                Text("Skipped entries are not proof of corruption. Their contents could not be measured.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.padding().frame(width: 300, alignment: .leading)
                        }
                }
            }
            if let p = progress {
                HStack {
                    if p.skipped > 0 && p.files == 0 {
                        Text("Size unavailable")
                    } else {
                        Text("Scanned allocation estimate: \(size(p.bytes))")
                        Text("File size: \(size(p.logicalBytes))").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let page = currentPage, !model.isRunning {
                        Text("Scanned \(page.finished.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.monospacedDigit()
                    .help("Allocation uses disk blocks. File size uses file lengths. Both count hard links once across this scan.")
            }
            if let scope = model.runningScope {
                Text(model.timingText).font(.callout).monospacedDigit()
                Text(verbatim: model.progress?.currentPath.nonEmpty ?? scope.path)
                    .lineLimit(1).truncationMode(.middle).font(.caption)
            }
            Text("Shared blocks can inflate allocation above capacity. This is not a savings estimate.")
                .foregroundStyle(.secondary).font(.callout)
                .help("Skipped folders may be protected, unavailable, or unreadable. Full Disk Access is optional; granting it in System Settings > Privacy & Security may improve coverage.")
            Divider()
            if let page = currentPage, !model.isRunning {
                reportBar(page)
                Picker("Results", selection: tabSelection) {
                    ForEach(FullDriveScanModel.Tab.allCases, id: \.self) { item in
                        if item != .frames || page.report.frames.count > 0 {
                            Text(item.rawValue).tag(item)
                        }
                    }
                }.pickerStyle(.segmented).labelsHidden()
                if tab == .files {
                    Toggle("Only files unchanged for 180+ days", isOn: $olderFilesOnly)
                    LargestScanFilesView(entries: olderFilesOnly ? page.report.olderFiles : page.report.largestFiles,
                                         olderOnly: olderFilesOnly, readOnly: snapshot != nil)
                } else {
                    folderResults(page)
                }
            } else if model.status == "Ready", let drive = selectedVolume {
                ContentUnavailableView("Ready to scan \(drive.name)", systemImage: drive.isStartup ? "internaldrive" : "externaldrive",
                                       description: Text("Measure folders on this drive. Files are not changed."))
            } else {
                Spacer()
            }
        }
        .padding(20).frame(minWidth: 760, idealWidth: 890, minHeight: currentPage == nil ? 430 : 610, idealHeight: 700)
        .onChange(of: inventory.volumes.map(\.id), initial: true) { _, _ in
            if inventory.lastUpdated != nil && !mounted { model.disconnected() }
        }
        .onChange(of: currentPage?.id) { selectedRow = nil; olderFilesOnly = false }
        .onChange(of: tab) { _, tab in
            if tab != .files { olderFilesOnly = false }
        }
        .onDisappear { model.stop() }
        .sheet(isPresented: $showLibrary) {
            SavedScansView(store: store, savedIDs: $model.savedIDs) { scan in
                snapshotTab = .largest
                snapshot = FullDriveScanModel.Page(id: scan.info.id, scope: scan.info.scope, report: scan.report,
                                                   started: scan.info.started, finished: scan.info.finished,
                                                   inventoryURL: nil, isFolder: false)
            }
        }
        .sheet(item: $projectRoot) { ProjectsView(root: $0.id) }
        .alert("Folder unavailable for review", isPresented: $failedReview) { Button("OK") {} }
        .alert("Scan report", isPresented: Binding(get: { model.exportError != nil },
                                                     set: { if !$0 { model.exportError = nil } })) {
            Button("OK") {}
        } message: { Text(model.exportError ?? "") }
    }

    @ViewBuilder private var scanControls: some View {
        Group {
            HStack(alignment: .center, spacing: 10) {
                Picker("Drive", selection: Binding(get: { model.volume.path }, set: { path in
                    if let volume = inventory.volumes.first(where: { $0.url.path == path }) { model.select(volume.url) }
                })) {
                    if !mounted {
                        Text(inventory.lastUpdated == nil ? "Loading drives…" : "\(model.volume.lastPathComponent) (unavailable)")
                            .tag(model.volume.path)
                    }
                    ForEach(inventory.volumes) { Text($0.name).tag($0.url.path) }
                }.disabled(model.isRunning)
                if model.isRunning {
                    Button("Stop") { model.stop() }
                } else {
                    Button("Explore Folder…") {
                        let picker = NSOpenPanel()
                        picker.canChooseFiles = false
                        picker.canChooseDirectories = true
                        picker.directoryURL = app.selectedRoot
                        if picker.runModal() == .OK, let folder = picker.url {
                            model.explore(folder, volumes: inventory.volumes, protectedPaths: app.folderReviewProtections())
                        }
                    }.disabled(inventory.volumes.isEmpty)
                    Button("Start Scan") { model.start(protectedPaths: app.folderReviewProtections()) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!mounted)
                    Menu {
                        Button("Scan and Save Full Inventory…") { Task { await scanWithInventory() } }
                    } label: {
                        Image(systemName: "chevron.down").font(.body.weight(.semibold))
                            .frame(width: 30, height: 30).contentShape(Rectangle())
                    }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden)
                        .fixedSize().disabled(!mounted)
                        .accessibilityLabel("Scan options").help("Scan options")
                }
            }
            .controlSize(.large)
            if let drive = selectedVolume {
                let free = drive.availableBytes.map { "\(size($0)) free" } ?? "Free space unavailable"
                let total = drive.totalBytes.map { "\(size($0)) total" } ?? "Total capacity unavailable"
                Text("Volume capacity (macOS): \(free) / \(total)").monospacedDigit().font(.callout)
            }
        }
    }

    private func reportBar(_ page: FullDriveScanModel.Page) -> some View {
        HStack(alignment: .center, spacing: 10) {
            if snapshot != nil {
                Button("Back to Scan") { snapshot = nil }
                Text(verbatim: page.scope.path).lineLimit(1).truncationMode(.middle).help(page.scope.path)
            } else {
                Button { model.back() } label: { Image(systemName: "chevron.backward") }
                    .disabled(!model.canGoBack).help("Back to previous report").accessibilityLabel("Back to previous report")
                Text("Last completed report: \(page.scope.path)").lineLimit(1).truncationMode(.middle).help(page.scope.path)
            }
            Spacer(minLength: 4)
            if page.isFolder {
                Button { model.refreshFolder(protectedPaths: app.folderReviewProtections()) } label: {
                    Image(systemName: "arrow.clockwise")
                }.help("Rescan this folder").accessibilityLabel("Rescan this folder")
            }
            if let saved = page.inventoryURL {
                Button { NSWorkspace.shared.activateFileViewerSelecting([saved]) } label: {
                    Image(systemName: "doc.text")
                }.help("Reveal the saved full inventory").accessibilityLabel("Reveal inventory")
            }
            if snapshot == nil {
                let saved = model.savedIDs.contains(page.id)
                Button {
                    saving = true
                    Task { await save(page) }
                } label: {
                    Text(saved ? "Saved" : (saving ? "Saving…" : "Save Scan")).frame(minWidth: 76)
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(saved || saving)
                .help("Save ranked results and paths locally in Saved Scans")
            }
            Button("Export Report…") { Task { await exportSummary(page) } }
                .disabled(exporting).help("Export a JSON report for sharing")
        }
        .controlSize(.large)
        .padding(.vertical, 3)
    }

    private func save(_ page: FullDriveScanModel.Page) async {
        defer { saving = false }
        let storage = store
        do {
            try await Task.detached(priority: .userInitiated) { try storage.save(page.snapshot) }.value
            model.savedIDs.insert(page.id)
        } catch { model.exportError = "Could not save scan. \(error.localizedDescription)" }
    }

    @ViewBuilder private func folderResults(_ page: FullDriveScanModel.Page) -> some View {
        let focused = page.report.focusedLargest
        let children = olderFirst ? page.report.childrenByAge : page.children
        let rows: [FolderFootprint] = switch tab {
        case .largest: showParents ? page.largest : focused
        case .review: page.review
        case .frames: page.report.renderFolders
        case .children, .files: children
        }
        HStack {
            if tab == .frames {
                Text("\(size(page.report.frames.bytes)) · \(page.report.frames.count) numbered PNGs")
                    .font(.headline).monospacedDigit()
            } else if tab == .children {
                Toggle("Most older data first", isOn: $olderFirst)
                    .help("Rank direct subfolders by allocation in files unchanged for 180 days or more.")
            } else if tab == .largest, page.largest.count > focused.count {
                Toggle("Show \(page.largest.count - focused.count) similar parents", isOn: $showParents)
                    .help("A child holds at least 99% of each hidden parent’s measured allocation. Other files and skips may still exist.")
            }
            Spacer()
            if tab != .frames && page.report.frames.count > 0 {
                Button("\(size(page.report.frames.bytes)) in frames") { tabSelection.wrappedValue = .frames }
                    .help("Inspect possible render frames in this scan")
            }
            Button("Older Files") { olderFilesOnly = true; tabSelection.wrappedValue = .files }
                .help("Show the largest files unchanged for at least 180 days in \(page.scope.path)")
            if snapshot == nil {
                Button("Projects…") { projectRoot = ProjectRoot(id: page.scope) }
                    .help("Analyze code projects inside \(page.scope.path)")
            }
        }
        if tab == .frames {
            Text("\(size(page.report.frames.hardLinkedBytes)) hard-linked, counted once at the first path. Compare versions and keep originals and final exports. Verify you can rerender before removing frames.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        } else {
            Text(tab == .children ? "Direct subfolders · Older = files unchanged for at least 180 days." :
                "Nested folders overlap. Older = files unchanged for at least 180 days.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if tab == .review {
            Text("\(size(page.report.reviewCoveredBytes)) in \(page.report.reviewFolderCount) \(page.report.reviewFolderCount == 1 ? "folder" : "folders") worth reviewing. Overlapping folders count once; this is not a deletion target.")
                .font(.callout)
        }
        if rows.count == DriveFolderScan.resultLimit {
            Text("Showing the top \(rows.count) entries.").font(.caption)
        }
        if rows.isEmpty {
            if tab == .frames {
                Text("Frames are directly in this folder.")
                if snapshot == nil {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([page.scope]) }
                }
            } else {
                Text(tab == .review ? "No cleanup candidates in this report." : "No subfolders. Check Largest Files or Older Files.")
            }
            Spacer()
        } else {
            List(rows, id: \.url, selection: $selectedRow) { row in
                HStack {
                    VStack(alignment: .leading) {
                        Text(verbatim: tab == .frames ? row.url.pathComponents.suffix(2).joined(separator: " / ") : row.url.lastPathComponent)
                            .font(.headline).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: row.url.path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(row.url.path)
                        Text(verbatim: tab == .frames ? "\(row.frames.count.formatted()) numbered PNGs" : row.reviewHint).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).help(row.reviewHint)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        if tab == .frames {
                            Text("\(size(row.frames.bytes)) frames").monospacedDigit()
                            Text("\(size(row.bytes)) folder total").font(.caption).monospacedDigit()
                        } else if row.files == 0 && row.skipped > 0 {
                            Text("Size unavailable")
                        } else {
                            Text(size(row.bytes)).monospacedDigit()
                            Text("Older: \(size(row.olderBytes))").font(.caption).monospacedDigit()
                        }
                        Text("\(row.files) \(row.files == 1 ? "file" : "files") · \(row.skipped) skipped").font(.caption)
                    }
                    if snapshot == nil {
                        if row.url.path != page.scope.path {
                            Button("Explore") {
                                model.drill(row.url, protectedPaths: app.folderReviewProtections())
                            }
                            .buttonStyle(.bordered)
                            .help("Scan only \(row.url.path) and rank its subfolders")
                        }
                        Menu {
                            Button("Scan This Folder") {
                                model.drill(row.url, protectedPaths: app.folderReviewProtections())
                            }.disabled(row.url.path == page.scope.path)
                            Button("Review Code Projects…") { projectRoot = ProjectRoot(id: row.url) }
                            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.url]) }
                            Button("Review Files") {
                                if app.prepareFolderReview(row.url) { dismiss() } else { failedReview = true }
                            }
                        } label: {
                            Image(systemName: "chevron.down").font(.body.weight(.semibold))
                                .frame(width: 24, height: 26).contentShape(Rectangle())
                        }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Folder actions").accessibilityLabel("Folder actions")
                    }
                }.padding(.vertical, 3).tag(row.url)
            }.frame(minHeight: 105)
            let evidence = rows.first(where: { $0.url == selectedRow }) ?? rows[0]
            Divider()
            HStack {
                Text("Folder details: \(evidence.url.lastPathComponent)").font(.headline).lineLimit(1)
                Spacer()
                if snapshot == nil {
                    Button("Review Files") {
                        if app.prepareFolderReview(evidence.url) { dismiss() } else { failedReview = true }
                    }
                }
            }
            FolderEvidenceView(row: evidence)
        }
    }

    @MainActor private func chooseDestination(_ panel: NSSavePanel) async -> URL? {
        guard var parent = NSApp.keyWindow ?? NSApp.mainWindow else { return nil }
        while let child = parent.attachedSheet { parent = child }
        guard await panel.beginSheetModal(for: parent) == .OK else { return nil }
        return panel.url
    }

    @MainActor private func scanWithInventory() async {
        let panel = NSSavePanel()
        panel.title = "Scan and Save Full Inventory"
        panel.nameFieldStringValue = "tidy-folder-inventory-\(Self.fileDate()).jsonl"
        panel.prompt = "Save and Scan"
        panel.message = "Record readable file and folder metadata, including full paths. On a large drive this can take several GB. Choose a new filename; nothing is uploaded. For a small Claude report, use Start Scan instead."
        guard let url = await chooseDestination(panel) else { return }
        model.start(protectedPaths: app.folderReviewProtections(), inventoryDestination: url)
    }

    @MainActor private func exportSummary(_ page: FullDriveScanModel.Page) async {
        guard !exporting else { return }
        exporting = true
        defer { exporting = false }
        let panel = NSSavePanel()
        panel.title = "Export Scan Report"
        panel.prompt = "Export"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "tidy-folder-review-\(Self.fileDate()).json"
        panel.message = "Save a compact report for review in Claude or another tool. Ranked folder paths and names may be private. No file contents are included; nothing is uploaded."
        let redact = NSButton(checkboxWithTitle: "Replace my home folder path with ~", target: nil, action: nil)
        redact.state = .on
        panel.accessoryView = redact
        guard let url = await chooseDestination(panel) else { return }
        let volume = snapshot == nil ? selectedVolume : nil
        let hideHome = redact.state == .on
        do {
            try await Task.detached(priority: .utility) {
                let data = try ScanExport.summary(report: page.report, scope: page.scope, volume: volume,
                                                  started: page.started, finished: page.finished, hideHome: hideHome)
                try data.write(to: url, options: .atomic)
            }.value
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { model.exportError = error.localizedDescription }
    }

    private static func fileDate() -> String {
        Date().ISO8601Format().replacingOccurrences(of: ":", with: "-")
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
