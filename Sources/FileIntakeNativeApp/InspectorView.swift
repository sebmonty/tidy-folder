import SwiftUI
import FileIntakeNativeCore

struct InspectorView: View {
    @EnvironmentObject private var model: AppModel
    var record: FileRecord?
    @State private var renameText = ""
    @State private var pendingTrash: FileRecord?
    @State private var pendingReset: FileRecord?
    @State private var showProject = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let record {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(record.name)
                                .font(.title3.bold())
                                .textSelection(.enabled)
                            Text(record.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }

                        guidance(record)
                        if record.scanIdentity != nil && [.image, .screenshot].contains(record.category) {
                            PreviewBox(record: record)
                        }
                        actionGrid(record)
                            .disabled(model.isCleaningDuplicates)
                        facts(record)

                        ReasonView(record: record)

                        DuplicateInspector(record: record)

                        if record.scanIdentity != nil && record.valueLevel != .neverDelete {
                            renameSection(record)
                                .disabled(model.isCleaningDuplicates)
                        }

                    }
                    .padding()
                }
                .onChange(of: record.id) {
                    renameText = record.suggestedName ?? record.name
                }
                .onAppear {
                    renameText = record.suggestedName ?? record.name
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 42))
                        .foregroundStyle(.secondary)
                    Text("Select a file")
                        .font(.headline)
                    Text("Review details, rename suggestions, duplicates, and protection controls here.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .confirmationDialog("Move this file to Trash?", isPresented: Binding(
            get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil } }
        ), presenting: pendingTrash) { item in
            Button("Move to Trash", role: .destructive) { model.moveToTrash(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in Text(item.path) }
        .alert("Clear your saved choices?", isPresented: Binding(
            get: { pendingReset != nil }, set: { if !$0 { pendingReset = nil } }
        ), presenting: pendingReset) { item in
            Button("Cancel", role: .cancel) {}
            Button("Clear Choices", role: .destructive) { model.clearDecision(item) }
        } message: { item in
            Text("Remove your Keep, Valuable and Never Delete settings for \(item.path) and rescan. Automatic safeguards still apply. No file will be removed.")
        }
    }

    private func guidance(_ record: FileRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(record.reviewAction, systemImage: record.canTrashIndividually ? "checklist" : "shield")
                .font(.headline)
            Text(verbatim: record.reviewGuidance)
                .fixedSize(horizontal: false, vertical: true)
            if record.isProjectFolder && !record.tags.contains("synced") && !record.tags.contains("dataless") {
                Button("Inspect Project") { showProject = true }
                    .buttonStyle(.borderedProminent)
                    .sheet(isPresented: $showProject) {
                        ProjectsView(root: URL(fileURLWithPath: record.path, isDirectory: true), scanOnOpen: true)
                    }
            }
            if model.canClearDecision(record) {
                Button("Clear My Choices…") { pendingReset = record }
                    .disabled(model.isCleaningDuplicates)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func facts(_ record: FileRecord) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                FactCard(title: "Size", value: record.sizeLabel)
                FactCard(title: "Type", value: record.isPackage ? "Folder or package" : (record.fileExtension.isEmpty ? "File" : record.fileExtension))
            }
            GridRow {
                FactCard(title: "On disk", value: record.allocatedBytes?.tidyHumanSize ?? "Not measured")
                FactCard(title: "Status", value: record.reviewStatus)
            }
            GridRow {
                FactCard(title: "Modified", value: record.modifiedAt.formatted(date: .abbreviated, time: .shortened))
                FactCard(title: "Category", value: record.category.label)
            }
            GridRow {
                FactCard(title: "Recorded access", value: record.lastOpenedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Not recorded")
                    .gridCellColumns(2)
                    .help("Filesystem access time. Background software can change it, and some volumes do not update it.")
            }
        }
    }

    private func renameSection(_ record: FileRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Rename", systemImage: "text.cursor")
                .font(.headline)
            TextField("New file name", text: $renameText)
            HStack {
                Button("Use Suggestion") {
                    renameText = record.suggestedName ?? record.name
                }
                .disabled(record.suggestedName == nil)

                Button("Rename") {
                    model.rename(record, to: renameText)
                }
                .buttonStyle(.borderedProminent)
                .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || record.valueLevel == .neverDelete)
            }
            if let suggestedName = record.suggestedName {
                Text("Suggested: \(suggestedName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding()
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator.opacity(0.35)))
    }

    private func actionGrid(_ record: FileRecord) -> some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            if record.scanIdentity != nil && record.valueLevel != .neverDelete {
                GridRow {
                    Button {
                        model.keep(record)
                    } label: {
                        Label("Keep", systemImage: "checkmark.circle")
                            .frame(maxWidth: .infinity)
                    }

                    Button {
                        model.markValuable(record)
                    } label: {
                        Label("Valuable", systemImage: "diamond")
                            .frame(maxWidth: .infinity)
                    }
                }
                GridRow {
                    Button {
                        model.markNeverDelete(record)
                    } label: {
                        Label("Never Delete", systemImage: "lock.shield")
                            .frame(maxWidth: .infinity)
                    }

                    Button {
                        pendingTrash = record
                    } label: {
                        Label("Trash", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(!record.canTrashIndividually || model.isEmptyingTrash)
                }
            }
            GridRow {
                Button {
                    model.reveal(record)
                } label: {
                    Label("Reveal in Finder", systemImage: "finder")
                        .frame(maxWidth: .infinity)
                }
                .gridCellColumns(2)
            }
        }
    }
}

struct PreviewBox: View {
    var record: FileRecord

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(.quaternary.opacity(0.25))
            if record.scanIdentity != nil, [.image, .screenshot].contains(record.category),
               let nsImage = NSImage(contentsOfFile: record.path) {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFit()
                    .padding(8)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: previewSymbol)
                        .font(.system(size: 42))
                    Text("No Preview")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.secondary)
            }
        }
        .frame(height: 210)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator.opacity(0.35)))
    }

    private var previewSymbol: String {
        switch record.category {
        case .video: "film"
        case .audio: "waveform"
        case .document: "doc.text"
        case .archive: "archivebox"
        case .installer: "shippingbox"
        case .code: "chevron.left.forwardslash.chevron.right"
        default: "doc"
        }
    }
}

struct FactCard: View {
    var title: String
    var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout)
                .lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator.opacity(0.35)))
    }
}

struct ReasonView: View {
    var record: FileRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Why")
                .font(.headline)
            ForEach(record.reasons, id: \.self) { reason in
                Label(reason, systemImage: "smallcircle.filled.circle")
                    .font(.callout)
            }
        }
    }
}

struct DuplicateInspector: View {
    @EnvironmentObject private var model: AppModel
    var record: FileRecord

    var body: some View {
        if let groupID = record.duplicateGroupID,
           let group = model.duplicateGroups.first(where: { $0.id == groupID }) {
            VStack(alignment: .leading, spacing: 8) {
                Label("\(group.fileIDs.count) exact copies", systemImage: "doc.on.doc")
                    .font(.headline)
                Button("Review Copies in Duplicates…") { model.selectedBucket = .duplicates }
                Text("Bulk review checks file contents and extended attributes before moving copies.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(model.records(for: group)) { duplicate in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.fileIDs.first == duplicate.id ? "Keep: \(duplicate.name)" : duplicate.name)
                            .font(.caption.weight(.semibold))
                        Text(duplicate.path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(duplicate.id == record.id ? Color.blue.opacity(0.1) : Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                Text("Only exact hash matches appear here. Protected files are never selected for deletion automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .background(Color.orange.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}
