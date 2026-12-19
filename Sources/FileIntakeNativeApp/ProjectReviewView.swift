import AppKit
import FileIntakeNativeCore
import SwiftUI
import UniformTypeIdentifiers

struct ProjectsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var root: URL?
    @State private var choosing = false
    @State private var status = "Ready"
    @State private var worker: Task<Void, Never>?
    @State private var report: ProjectReviewReport?
    @State private var selection: URL?
    @State private var order = Order.size
    private enum Order: String, CaseIterable {
        case size = "Largest", quiet = "Oldest work", generated = "Builds and dependencies"
    }

    private func ranked(_ projects: [ProjectReview]) -> [ProjectReview] {
        switch order {
        case .size: projects
        case .quiet: projects.sorted { ($0.latestWork ?? .distantFuture) < ($1.latestWork ?? .distantFuture) }
        case .generated: projects.sorted { $0.dependencies + $0.generated > $1.dependencies + $1.generated }
        }
    }

    @State private var scanOnOpen: Bool

    init(root: URL? = nil, scanOnOpen: Bool = false) {
        _root = State(initialValue: root)
        _scanOnOpen = State(initialValue: scanOnOpen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Projects").font(.title2.bold())
                Spacer()
                Button("Done") { stop(); dismiss() }
            }
            HStack {
                Button("Choose Folder…") { choosing = true }.disabled(worker != nil)
                Text(verbatim: root?.path ?? "No folder selected")
                    .lineLimit(1).truncationMode(.middle).help(root?.path ?? "")
                Spacer()
                if worker != nil {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { stop() }
                } else {
                    Button("Scan Projects") { start() }
                        .buttonStyle(.borderedProminent).disabled(root == nil)
                }
            }
            Text(status).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            Divider()
            if let report, !report.largest.isEmpty {
                Picker("Sort projects", selection: $order) {
                    ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                    .onChange(of: order) { selection = ranked(report.largest).first?.url }
                HStack(spacing: 12) {
                    List(ranked(report.largest), selection: $selection) { project in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(verbatim: project.url.lastPathComponent)
                                    .font(.headline).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(size(project.bytes)).monospacedDigit()
                            }
                            Text(verbatim: project.url.path).lineLimit(1).truncationMode(.middle)
                                .font(.caption).foregroundStyle(.secondary)
                            Label(project.remote.summary, systemImage: "arrow.triangle.branch")
                                .font(.caption)
                            Text("Work: \(project.latestWork?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown") · Builds & deps: \(size(project.dependencies + project.generated))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3).help(project.url.path).tag(project.id)
                    }
                    .frame(minWidth: 275, idealWidth: 330, maxWidth: 420)
                    Divider()
                    if let project = report.largest.first(where: { $0.id == selection }) {
                        ProjectReviewDetail(project: project).id(project.id)
                    } else {
                        ContentUnavailableView("Select a project", systemImage: "folder")
                    }
                }
                Text("Largest 200 by file allocation. Parents include nested projects. Hard links count once; shared blocks may overlap. Sizes are not savings estimates.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: "folder.badge.gearshape")
                } description: {
                    Text("Local folders only. Git markers and common manifests are checked outside dependency and build trees. Links, placeholders and other volumes are skipped.")
                }
            }
        }
        .padding(20).frame(minWidth: 800, idealWidth: 940, minHeight: 530, idealHeight: 640)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                root = url
                report = nil
                selection = nil
                status = "Ready"
            case .failure: status = "Could not select the folder."
            }
        }
        .onAppear {
            if scanOnOpen { scanOnOpen = false; order = .generated; start() }
        }
        .onDisappear { stop() }
    }

    private var emptyTitle: String {
        if worker != nil { return "Scanning projects…" }
        if report?.unavailable == true { return "Folder unavailable" }
        return report == nil ? "Project review" : "No projects found in scanned folders"
    }

    private func start() {
        guard let root, worker == nil else { return }
        #if FIXTURE_QA
        guard FixtureVolumeScope.allows(root) else { status = "Fixture volume required."; return }
        #endif
        selection = nil
        report = nil
        status = "Scanning…"
        let (stream, sink) = AsyncStream<ProjectReviewProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let scan = Task.detached(priority: .utility) {
            let scoped = root.startAccessingSecurityScopedResource()
            defer {
                if scoped { root.stopAccessingSecurityScopedResource() }
                sink.finish()
            }
            return ProjectReviewScan.run(root: root, progress: { sink.yield($0) })
        }
        worker = Task { @MainActor in
            await withTaskCancellationHandler {
                for await update in stream {
                    guard !Task.isCancelled else { return }
                    status = "\(update.projects) projects · \(update.files) files · \(update.skipped) skipped"
                }
                let result = await scan.value
                guard !Task.isCancelled else { return }
                report = result
                selection = ranked(result.largest).first?.id
                if result.unavailable { status = "Choose a readable local folder without symbolic links." }
                worker = nil
            } onCancel: { scan.cancel() }
        }
    }

    private func stop() {
        worker?.cancel()
        worker = nil
        status = "Scan cancelled"
    }
}

private extension ProjectReviewRemote {
    var summary: String {
        switch self {
        case .github: "GitHub URL detected"
        case .other: "Other or unrecognized remote"
        case .noURL: "No remote URL detected"
        case .unknown: "Git metadata inconclusive"
        case .noMarker: "No local Git marker"
        case .enclosingRepository: "Inside a Git repository"
        }
    }
}

private func size(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

private struct ProjectReviewDetail: View {
    let project: ProjectReview
    @State private var copied = false

    private var recommendation: String {
        let generated = project.dependencies + project.generated
        if generated >= 100_000_000 {
            return "Review \(size(generated)) of dependencies and build output first. Check lockfiles and rebuild from a clean copy before removing anything."
        }
        if project.remote == .noMarker || project.remote == .noURL {
            return "Consider a private GitHub repository for the source. Back up local-only assets and check for secrets first."
        }
        return "Check for unpushed work. Compare a fresh clone against this folder before considering local cleanup."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: project.url.lastPathComponent).font(.title3.bold())
                .lineLimit(1).truncationMode(.middle)
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    Text(verbatim: project.url.path).font(.caption).textSelection(.enabled)
                    Text(recommendation).font(.callout.weight(.medium))
                    LabeledContent("Project marker", value: project.marker)
                    LabeledContent("Latest work file change",
                                   value: project.latestWork?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown")
                    Divider()
                    LabeledContent("Allocated", value: size(project.bytes)).bold()
                    LabeledContent("Likely dependencies", value: size(project.dependencies))
                    LabeledContent("Likely builds and caches", value: size(project.generated))
                    LabeledContent("Git metadata", value: size(project.gitBytes))
                    Text("Folder names are hints. Work dates exclude these three groups. Generated folders can contain unique edits.")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Label("Local-only risks", systemImage: "exclamationmark.triangle").font(.headline)
                    Text("\(project.remote.summary). Local config only; no check of sync, visibility, changes or backup.")
                    if project.skipped > 0 {
                        Text("\(project.skipped) entries skipped. Evidence is incomplete.").bold()
                    }
                    if let count = project.outsideIndex {
                        Text("\(count) files not matched in the Git index, possibly ignored or untracked. Includes builds; excludes nested repositories.")
                    } else {
                        Text("Index comparison unavailable. Check for ignored and untracked files.")
                    }
                    if project.ignoreRules { Text("Ignore file found. Ignore rules were not evaluated.") }
                    if project.secretNames > 0 {
                        Text("\(project.secretNames) possible secret filenames. Review before sharing.").bold()
                    }
                    if project.lfs { Text("Git LFS indicators found. Verify the actual objects, not just pointers.").bold() }
                    Text("Filename and metadata hints can miss risks. Keep the original.")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Text("Backup and publishing checklist").font(.headline)
                    Text(ProjectReview.checklist).textSelection(.enabled).lineSpacing(3)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
            }
            HStack {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([project.url])
                }
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(project.url.path, forType: .string)
                }.help("Copy the project location for GitHub Desktop")
                Button(copied ? "Checklist Copied" : "Copy Checklist") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(ProjectReview.checklist, forType: .string)
                }
            }
        }
        .frame(minWidth: 390, maxWidth: .infinity, alignment: .leading)
    }
}
