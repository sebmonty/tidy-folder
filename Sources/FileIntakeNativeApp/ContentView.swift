import SwiftUI
import FileIntakeNativeCore

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var fullScan = FullDriveScanModel()
    @State private var showsFullScan = false

    var body: some View {
        NavigationSplitView {
            SidebarView(showsFullScan: $showsFullScan)
                .navigationSplitViewColumnWidth(min: 220, ideal: 250)
        } content: {
            MainReviewView(showsFullScan: $showsFullScan)
                .environmentObject(fullScan)
                .navigationSplitViewColumnWidth(min: 480, ideal: 680)
        } detail: {
            InspectorView(record: model.selectedRecord)
                .navigationSplitViewColumnWidth(min: 340, ideal: 400)
        }
        .sheet(isPresented: $showsFullScan) {
            FullDriveScanView().environmentObject(fullScan)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.chooseFolder()
                } label: {
                    Label("Choose Folder", systemImage: "folder")
                }

                Button {
                    model.scanSelectedFolder()
                } label: {
                    Label("Scan", systemImage: "waveform.path.ecg.rectangle")
                }
                .disabled(model.selectedRoot == nil || model.isScanning)
            }
        }
        .alert("Tidy Folder", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showsFullScan: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 36, height: 36)
                        .accessibilityHidden(true)
                    Text("Tidy Folder")
                        .font(.title2.bold())
                }
                Text(model.selectedRoot?.path(percentEncoded: false) ?? "Choose a folder to clean up.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)

                Button {
                    model.chooseFolder()
                } label: {
                    Label("Choose Folder...", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)

                HStack {
                    Button("Downloads") { model.chooseDownloads() }
                    Button("Desktop") { model.chooseDesktop() }
                }
                .buttonStyle(.bordered)
            }

            Divider()

            VStack(alignment: .leading) {
                Toggle("Include subfolders", isOn: $model.includeSubfolders)
                Toggle("Find duplicates", isOn: $model.findDuplicates)
                Toggle("Suggest screenshot names", isOn: $model.suggestScreenshotNames)
            }
            .disabled(model.isScanning || model.isCleaningDuplicates)

            Button {
                if model.isScanning { model.stopScan() } else { model.scanSelectedFolder() }
            } label: {
                if model.isScanning {
                    Label("Stop Scan", systemImage: "stop.circle")
                } else {
                    Label("Scan Folder", systemImage: "sparkle.magnifyingglass")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.selectedRoot == nil || model.isCleaningDuplicates)

            Button {
                showsFullScan = true
            } label: {
                Label("Full Drive Scan…", systemImage: "internaldrive")
            }
            .help("Find large folders and cleanup candidates on a drive")

            if model.isScanning {
                ProgressView()
            }

            Text(model.scanStatus)
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            List(ReviewBucket.allCases, selection: $model.selectedBucket) { bucket in
                Label(bucket.label, systemImage: icon(for: bucket))
                    .tag(bucket)
            }
            .listStyle(.sidebar)

            Divider()
            SidebarUtilities()
        }
        .padding()
    }

    private func icon(for bucket: ReviewBucket) -> String {
        switch bucket {
        case .all: "tray.full"
        case .cleanup: "checklist"
        case .duplicates: "doc.on.doc"
        case .large: "externaldrive"
        case .small: "paperclip"
        case .valuable: "diamond"
        case .neverDelete: "lock.shield"
        case .automatic: "shield"
        case .screenshots: "camera.viewfinder"
        case .downloads: "arrow.down.circle"
        }
    }
}

struct MainReviewView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showsFullScan: Bool

    var body: some View {
        VStack(spacing: 0) {
            DashboardView()
                .padding([.top, .horizontal])

            HStack {
                Text(model.selectedBucket.label)
                    .font(.title3.bold())
                    .fixedSize()
                Spacer()
                TextField("Filter files", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
            }
            .padding()

            if model.selectedBucket == .duplicates, !model.records.isEmpty {
                DuplicateCleanupBanner()
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }

            if let recursive = model.scannedSubfolders {
                HStack(spacing: 8) {
                    if !recursive {
                        Label("Top level only", systemImage: "folder")
                        Spacer()
                        Button("Scan Including Subfolders") { model.scanIncludingSubfolders() }
                            .buttonStyle(.borderedProminent)
                    } else if !model.includeSubfolders {
                        Text("Results include subfolders.")
                        Spacer()
                        Button("Rescan Top Level Only") { model.scanSelectedFolder() }
                    } else {
                        Label("Folder and subfolders", systemImage: "folder")
                            .foregroundStyle(.secondary)
                            .help("File review skips hidden items and keeps projects and packages together. Home scans also skip Library, Applications and node_modules.")
                        Spacer()
                        LargestFilesButton(showsFullScan: $showsFullScan)
                    }
                }
                .disabled(model.isCleaningDuplicates)
                .padding(.horizontal).padding(.bottom, 10)
            }

            if model.result == nil {
                EmptyScanView(showsFullScan: $showsFullScan)
            } else {
                ReviewTableView()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct LargestFilesButton: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var fullScan: FullDriveScanModel
    @EnvironmentObject private var storage: StorageVolumeModel
    @Binding var showsFullScan: Bool

    var body: some View {
        Button("Find Largest Files") {
            guard let root = model.selectedRoot else { return }
            fullScan.explore(root, volumes: storage.volumes, protectedPaths: model.folderReviewProtections(),
                             showLargestFiles: true)
            if fullScan.isRunning {
                showsFullScan = true
            } else {
                model.errorMessage = "The selected drive is unavailable. Reconnect it and try again."
            }
        }
        .disabled(model.isScanning || model.isCleaningDuplicates || fullScan.isRunning || storage.volumes.isEmpty)
        .help("Scan this folder and its subfolders by disk usage, including hidden items and project contents. Read-only, up to 50 files.")
    }
}

struct DashboardView: View {
    @EnvironmentObject private var model: AppModel
    @State private var tool: Tool?

    private enum Tool: String, Identifiable {
        case projects, models, archive, history
        var id: Self { self }
    }

    var body: some View {
        let summary = model.summary
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                Button { tool = .projects } label: { Label("Projects", systemImage: "chevron.left.forwardslash.chevron.right") }
                    .help("Find large code projects and review GitHub readiness")
                Button { tool = .models } label: { Label("Local Models", systemImage: "cpu") }
                    .help("Scan Ollama models or a local model folder")
                Button { tool = .archive } label: { Label("Archive", systemImage: "externaldrive.badge.plus") }
                    .help("Review visible files for copying to an external drive or Google Drive")
                    .disabled(model.result == nil || model.isCleaningDuplicates)
                Spacer(minLength: 0)
                Button { tool = .history } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                    .disabled(model.isCleaningDuplicates || model.isEmptyingTrash)
            }
            .buttonStyle(.borderless)
            .sheet(item: $tool) { tool in
                switch tool {
                case .projects: ProjectsView(root: model.selectedRoot)
                case .models: LocalModelsView()
                case .archive: ArchiveCopyView(records: model.archiveCandidates, onVerified: model.recordArchive)
                case .history: HistoryView()
                }
            }
            if model.result != nil {
                HStack(spacing: 8) {
                    Button { model.selectedBucket = .all } label: {
                        SummaryCard(title: "Scanned", value: "\(summary.totalFiles) items",
                                    detail: scannedSize(summary), symbol: "doc")
                    }
                    Button { model.selectedBucket = .duplicates } label: {
                        SummaryCard(title: "Duplicates", value: "\(summary.duplicateGroups) groups",
                                    detail: "Review copies", symbol: "doc.on.doc")
                    }
                    Button { model.selectedBucket = .large } label: {
                        SummaryCard(title: "Large files", value: "\(summary.largeFiles)",
                                    detail: "100 MiB or more", symbol: "externaldrive")
                    }
                }.buttonStyle(.plain)
            }
        }
    }

    private func scannedSize(_ summary: ScanSummary) -> String {
        guard model.records.contains(where: { $0.sizeClass == .notMeasured }) else {
            return summary.totalBytes.tidyHumanSize
        }
        return summary.totalBytes == 0 ? "Size incomplete" : "\(summary.totalBytes.tidyHumanSize) measured"
    }
}

struct SummaryCard: View {
    var title: String
    var value: String
    var detail: String
    var symbol: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 28, height: 28)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.headline)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 82)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator.opacity(0.35)))
    }
}

struct DuplicateCleanupBanner: View {
    @EnvironmentObject private var model: AppModel
    @State private var review: DuplicateCleanupPlan?

    var body: some View {
        let plan = model.duplicateCleanupPlan
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(plan.pairs.count) visible extra copies · \(plan.groupCount) groups").font(.headline)
                Text("One copy per group and all protected items stay in place.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Review Copies…") { review = plan }
                .buttonStyle(.borderedProminent)
                .disabled(plan.pairs.isEmpty || model.isScanning || model.isCleaningDuplicates || model.isEmptyingTrash)
        }
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .sheet(item: $review) { DuplicateReviewView(plan: $0) }
    }
}

struct EmptyScanView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showsFullScan: Bool

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: model.selectedRoot == nil ? "internaldrive" : "folder")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text(model.selectedRoot?.lastPathComponent ?? "Find what’s taking up space")
                .font(.title2.bold())
                .lineLimit(2)
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            HStack {
                if model.selectedRoot == nil {
                    Button("Full Drive Scan…") { showsFullScan = true }
                        .buttonStyle(.borderedProminent)
                } else if model.exceededReviewLimit != nil {
                    LargestFilesButton(showsFullScan: $showsFullScan)
                        .buttonStyle(.borderedProminent)
                } else if !model.isScanning {
                    Button("Scan Folder") { model.scanSelectedFolder() }
                        .buttonStyle(.borderedProminent).disabled(model.isScanning || model.isCleaningDuplicates)
                    LargestFilesButton(showsFullScan: $showsFullScan)
                }
                Button("Choose Folder...") { model.chooseFolder() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var message: String {
        if let limit = model.exceededReviewLimit {
            return "More than \(limit.formatted()) items. Find the 50 largest files by disk usage in this folder and its subfolders, or choose a smaller folder for duplicate review."
        }
        if model.isScanning { return model.scanStatus }
        if model.selectedRoot == nil { return "Rank folders across a drive, or choose one folder to review its files." }
        return model.includeSubfolders ? "Folder and subfolders" : "Top level only"
    }
}

struct ReviewTableView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let rows = model.filteredRecords
        let cleanup = model.selectedBucket == .cleanup || model.selectedBucket == .small
        if cleanup && !rows.isEmpty {
            let bytes = rows.reduce(Int64(0)) { $0 + ($1.allocatedBytes ?? 0) }
            HStack {
                Text("\(rows.count) to review").fontWeight(.medium)
                Spacer()
                Text("\(bytes.tidyHumanSize) allocated, not guaranteed savings")
                    .foregroundStyle(.secondary)
            }
            .font(.callout).monospacedDigit().padding(.horizontal).padding(.bottom, 8)
        }
        if rows.isEmpty {
            ContentUnavailableView {
                Label(model.searchText.isEmpty ? emptyTitle : "No matching files", systemImage: "tray")
            } description: {
                if model.scannedSubfolders == false {
                    Text("Subfolders were not scanned.")
                } else if model.selectedBucket == .large && model.searchText.isEmpty {
                    Text("File review excludes hidden items and keeps projects together. Find Largest Files also checks inside them.")
                }
            } actions: {
                if !model.searchText.isEmpty {
                    Button("Clear Filter") { model.searchText = "" }
                } else if model.selectedBucket == .small {
                    Button("Review All Sizes") { model.selectedBucket = .cleanup }
                } else if model.selectedBucket != .all {
                    Button("Review All") { model.selectedBucket = .all }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(rows, selection: $model.selectedRecordID) { record in
                FileRow(record: record)
                    .tag(record.id)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        model.select(record)
                    }
            }
            .listStyle(.inset)
        }
    }

    private var emptyTitle: String {
        switch model.selectedBucket {
        case .all: "No files to review"
        case .large: "No items of 100 MiB or more"
        case .small: "No small cleanup candidates"
        case .cleanup: "No extra copies, installers or archives to review"
        case .neverDelete: "No Never Delete rules apply here"
        default: "No items in this category"
        }
    }
}

struct FileRow: View {
    var record: FileRecord

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol(for: record))
                .foregroundStyle(color(for: record))
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(record.name)
                        .font(.headline)
                        .lineLimit(1)
                    if record.isUserLocked {
                        Label("Never Delete", systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else if record.blocksTrash || record.isPackage || record.scanIdentity == nil {
                        Label(record.reviewStatus, systemImage: "shield")
                            .font(.caption).foregroundStyle(.secondary).fixedSize()
                    } else if record.valueLevel == .valuable || record.valueLevel == .likelyValuable {
                        Label(record.valueLevel.label, systemImage: "diamond.fill")
                            .font(.caption)
                            .foregroundStyle(.blue)
                    }
                }
                Text(record.parentPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack {
                    Badge(text: record.reviewAction, tint: color(for: record))
                    Badge(text: record.category.label, tint: .secondary)
                    if record.sizeClass != .notMeasured {
                        Badge(text: record.sizeClass.label, tint: .secondary)
                    }
                    if record.duplicateGroupID != nil {
                        Badge(text: "Duplicate", tint: .orange)
                    }
                }
            }

            Spacer()

            VStack(alignment: .trailing) {
                Text(record.sizeLabel)
                    .font(.headline)
                Text(record.modifiedAt, style: .date)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    private func symbol(for record: FileRecord) -> String {
        switch record.category {
        case .screenshot: "camera.viewfinder"
        case .image: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .document: "doc.text"
        case .archive: "archivebox"
        case .installer: "shippingbox"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .data: "tablecells"
        case .download: "arrow.down.doc"
        case .other: "doc"
        }
    }

    private func color(for record: FileRecord) -> Color {
        if record.isUserLocked { return .red }
        if record.blocksTrash || record.scanIdentity == nil { return .secondary }
        switch record.suggestedAction {
        case .keep:
            return .green
        case .review:
            return .orange
        case .rename:
            return .blue
        case .trash:
            return .red
        case .protect:
            return .red
        }
    }
}

struct Badge: View {
    var text: String
    var tint: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.12))
            .foregroundStyle(tint)
            .clipShape(Capsule())
    }
}
