import AppKit
import FileIntakeNativeCore
import SwiftUI

struct LocalModelsView: View {
    private enum Location: Hashable { case standard, environment, custom }
    private static let locations = LocalModelLocations()
    @Environment(\.dismiss) private var dismiss
    @State private var location: Location = locations.environmentStore == nil ? .standard : .environment
    @State private var custom: URL?
    @State private var inventory: LocalModelInventory?
    @State private var worker: Task<Void, Never>?
    @State private var message: String?
    @State private var threshold = 0
    @State private var query = ""
    @State private var selection: URL?
    @State private var observing = false
    @State private var observationStatus = ""
    @State private var today = LocalModelObservations.day()
    @State private var history = LocalModelObservations(today: LocalModelObservations.day())

    private var root: URL? {
        switch location {
        case .standard: Self.locations.defaultStore
        case .environment: Self.locations.environmentStore
        case .custom: custom
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Local Models", systemImage: "cpu").font(.title2.bold())
                Spacer()
                Button("Done") { observing = false; stop(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Picker("Location", selection: $location) {
                    Text("Ollama default").tag(Location.standard)
                    if Self.locations.environmentStore != nil {
                        Text("OLLAMA_MODELS").tag(Location.environment)
                    }
                    if custom != nil { Text("Custom folder").tag(Location.custom) }
                }
                .disabled(worker != nil)
                Button("Choose Folder…", action: chooseFolder).disabled(worker != nil)
                if worker != nil {
                    ProgressView().controlSize(.small)
                    Button("Cancel", action: stop)
                } else {
                    Button(inventory == nil ? "Scan" : "Rescan", action: start)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            Text(verbatim: root?.path ?? "").lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary).textSelection(.enabled).help(root?.path ?? "")
            Divider()
            if let inventory {
                results(inventory)
            } else {
                ContentUnavailableView {
                    Label(worker == nil ? "Ollama & GGUF" : "Scanning…", systemImage: "internaldrive")
                } description: {
                    Text(message ?? "Read-only inventory of Ollama tags and .gguf files in this folder and its subfolders.")
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                Label("Storage options", systemImage: "externaldrive").font(.headline)
                Text("External disk: Quit Ollama before copying the entire store. Point OLLAMA_MODELS at the local copy and verify it before retiring the original.")
                Text("Drive: Archive a backup, not a live store. Keep custom weights and recipes. For public tags, verify availability before relying on a re-pull; tags can change. Never remove shared blobs by hand.")
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(minWidth: 850, idealWidth: 920, minHeight: 650, idealHeight: 700)
        .buttonStyle(.automatic)
        .onAppear { refreshHistory() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refreshHistory() }
        .task(id: observing) {
            if observing { await observeLoads() }
        }
        .onDisappear { observing = false; stop() }
        .onChange(of: root) { reset() }
    }

    @ViewBuilder
    private func results(_ report: LocalModelInventory) -> some View {
        let rows = report.models.filter { model in
            let age = model.daysSinceAccess(at: report.scannedAt)
            let matchesAge = threshold == 0 || (threshold < 0 ? age == nil : (age ?? -1) >= threshold)
            return matchesAge && (query.isEmpty || model.name.localizedCaseInsensitiveContains(query))
        }
        HStack {
            Text("\(report.models.count) models · \(report.totalBytes.tidyHumanSize) total · \(report.sharedBytes.tidyHumanSize) shared")
                .font(.headline).monospacedDigit()
            Spacer()
            Text("\(report.skipped) skipped").foregroundStyle(.secondary)
                .help("Links, inaccessible locations, cloud placeholders, unreadable or oversized manifests and volume boundaries")
        }
        if report.limited {
            Label("Partial results: scan limit reached. Choose a smaller folder.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
        Text("Total counts each observed file once. Logical sizes include shared layers per row, not space guaranteed to free.")
            .font(.callout).foregroundStyle(.secondary)
        if report.models.contains(where: { $0.kind == .ollama }) {
            HStack {
                Toggle("Observe loaded models", isOn: $observing)
                    .toggleStyle(.switch).controlSize(.small)
                    .help("Checks 127.0.0.1:11434/api/ps once a minute while this sheet is open. Saves matching Ollama names and local days only, never prompts.")
                Text("Every minute while open · Loaded doesn’t mean used")
                    .foregroundStyle(.secondary)
                Spacer()
                if observing {
                    Text(observationStatus).foregroundStyle(.secondary).monospacedDigit()
                }
            }.font(.callout)
        }
        HStack {
            TextField("Filter models", text: $query).textFieldStyle(.roundedBorder)
            Picker("Recorded access", selection: $threshold) {
                Text("All").tag(0)
                ForEach([30, 60, 90, 180, 365], id: \.self) { days in
                    Text("\(days)+ days ago").tag(days)
                }
                Text("Unknown").tag(-1)
            }.fixedSize()
            Text("\(rows.count) shown").monospacedDigit().foregroundStyle(.secondary)
        }
        Table(rows, selection: $selection) {
            TableColumn("Model") { model in
                VStack(alignment: .leading) {
                    Text(verbatim: model.name).lineLimit(1).truncationMode(.middle).help(model.name)
                    if model.missingFiles > 0 {
                        Text("\(model.missingFiles) unavailable references").font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            TableColumn("Format") { Text($0.kind.rawValue) }.width(60)
            TableColumn("Size") { Text($0.bytes.tidyHumanSize) }.width(85)
            TableColumn("Shared") { Text($0.sharedBytes.tidyHumanSize) }.width(85)
            TableColumn("Recorded access") { model in
                if let date = model.recordedAccess {
                    Text(date, style: .date).help(date.formatted())
                } else {
                    Text("Unknown").foregroundStyle(.secondary)
                }
            }.width(135)
            TableColumn("Loaded · 90 days") { model in
                if model.kind == .gguf {
                    Text("N/A").foregroundStyle(.secondary)
                } else if let seen = history.summary(for: model.name, today: today) {
                    let latest = seen.daysSinceLatest == 0 ? "today" : "\(seen.daysSinceLatest)d ago"
                    Text("\(seen.daysSeen)d · \(latest)")
                        .help("Distinct local days seen loaded and most recent observation. Matched by tag, not by file or version.")
                } else {
                    Text("Not observed").foregroundStyle(.secondary)
                }
            }.width(135)
        }
        .overlay {
            if rows.isEmpty {
                Text(report.models.isEmpty ? "No models found in the folders scanned." : "No matches for these filters.")
                    .foregroundStyle(.secondary)
            }
        }
        if let selected = rows.first(where: { $0.url == selection }) {
            HStack {
                Text(selected.kind == .ollama ? "Manifest" : "File").bold()
                Text(verbatim: selected.url.path).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled).help(selected.url.path)
                Spacer()
                Button { NSWorkspace.shared.activateFileViewerSelecting([selected.url]) } label: {
                    Image(systemName: "magnifyingglass")
                }.help("Reveal in Finder").accessibilityLabel("Reveal in Finder")
            }
        }
        Text("Recorded access is not last use. It’s the latest file access for the GGUF or referenced blobs, including shared layers and config. Other apps can update it, and macOS may not record every read. Unknown dates are excluded from age filters.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func refreshHistory(adding matches: Set<String> = []) {
        today = LocalModelObservations.day()
        history = LocalModelLoadObserver.history(today: today, adding: matches)
    }

    private func observeLoads() async {
        guard let inventory else { return }
        let names = Set(inventory.models.filter { $0.kind == .ollama }.map(\.name))
        guard !names.isEmpty else { return }
        observationStatus = "Checking…"
        while observing && !Task.isCancelled {
            let next = ContinuousClock.now.advanced(by: .seconds(60))
            do {
                let matches = try await LocalModelLoadObserver.sample(scanned: names)
                guard observing, !Task.isCancelled else { return }
                refreshHistory(adding: matches)
                observationStatus = "\(matches.count) matched at \(Date().formatted(date: .omitted, time: .shortened))"
            } catch {
                guard observing, !Task.isCancelled else { return }
                observationStatus = "Ollama unavailable"
            }
            do { try await Task.sleep(until: next, clock: .continuous) }
            catch { return }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.resolvesAliases = false
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        custom = url
        location = .custom
    }

    private func start() {
        guard let root, worker == nil else { return }
        reset()
        #if FIXTURE_QA
        guard FixtureVolumeScope.allows(root) else {
            message = "Choose a fixture volume folder."
            return
        }
        #endif
        let scan = Task.detached(priority: .utility) { try LocalModelScanner.scan(root: root) }
        worker = Task { @MainActor in
            let result = await withTaskCancellationHandler {
                await scan.result
            } onCancel: { scan.cancel() }
            guard !Task.isCancelled else { return }
            worker = nil
            switch result {
            case .success(let report): inventory = report
            case .failure(let error): message = error.localizedDescription
            }
        }
    }

    private func stop() {
        guard let worker else { return }
        worker.cancel()
        self.worker = nil
        message = "Scan cancelled."
    }

    private func reset() {
        observing = false
        stop()
        selection = nil
        message = nil
        inventory = nil
        query = ""
        threshold = 0
    }
}
