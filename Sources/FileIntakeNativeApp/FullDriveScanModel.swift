import Combine
import FileIntakeNativeCore
import Foundation

@MainActor
final class FullDriveScanModel: ObservableObject {
    enum Tab: String, CaseIterable {
        case largest = "Largest Folders", review = "Cleanup Candidates", children = "At This Level", files = "Largest Files"
        case frames = "Render Frames"
    }

    @Published var tab = Tab.largest
    @Published var savedIDs: Set<UUID> = []
    struct Page: Sendable {
        let id: UUID
        let scope: URL
        let report: DriveFolderReport
        let started: Date
        let finished: Date
        let inventoryURL: URL?
        let isFolder: Bool
        var largest: [FolderFootprint] { report.largest }
        var review: [FolderFootprint] { report.review }
        var children: [FolderFootprint] { report.children }
        var totals: DriveFolderProgress { report.progress }
        var snapshot: SavedScan {
            SavedScan(id: id, scope: scope, started: started, finished: finished, report: report)
        }
    }

    private enum Event: Sendable {
        case update(DriveFolderProgress)
        case failedToStart(String)
        case finished(Page, inventoryError: String?)
    }

    @Published private(set) var volume = URL(fileURLWithPath: "/", isDirectory: true)
    @Published private(set) var runningScope: URL?
    @Published private(set) var progress: DriveFolderProgress?
    @Published private(set) var page: Page?
    @Published private(set) var status = "Ready"
    @Published private(set) var timingText = ""
    @Published var exportError: String?
    private let timing = DriveScanTiming()
    private var history: [(page: Page, tab: Tab)] = []
    private var generation = UUID()
    private var scan: Task<Void, Never>?
    private var consumer: Task<Void, Never>?
    var isRunning: Bool { runningScope != nil }
    var canGoBack: Bool { !history.isEmpty && !isRunning }

    deinit { scan?.cancel(); consumer?.cancel() }

    func select(_ url: URL) {
        guard url != volume else { return }
        stop()
        history.removeAll()
        page = nil
        progress = nil
        volume = url
        status = "Ready"
    }

    func disconnected() {
        stop()
        history.removeAll()
        page = nil
        progress = nil
        status = "Selected drive disconnected."
    }

    func start(protectedPaths: Set<String>, inventoryDestination: URL? = nil) {
        guard !isRunning else { return }
        begin(volume, roots: DriveSearch.orderedRoots([volume]), protectedPaths: protectedPaths, drill: false,
              inventoryDestination: inventoryDestination)
    }

    func explore(_ folder: URL, volumes: [StorageVolume], protectedPaths: Set<String>, showLargestFiles: Bool = false) {
        guard !isRunning, folder.isFileURL,
              let drive = volumes.filter({ $0.isStartup || folder.path == $0.url.path ||
                  folder.path.hasPrefix($0.url.path + "/") }).max(by: { $0.url.path.count < $1.url.path.count })
        else { return }
        select(drive.url)
        begin(folder, roots: [folder], protectedPaths: protectedPaths, drill: true, showLargestFiles: showLargestFiles)
    }

    func drill(_ folder: URL, protectedPaths: Set<String>) {
        guard !isRunning, let page, folder != page.scope,
              [page.children, page.report.childrenByAge, page.largest, page.review, page.report.renderFolders]
                .contains(where: { $0.contains { $0.url == folder } }) else { return }
        begin(folder, roots: [folder], protectedPaths: protectedPaths, drill: true)
    }

    func refreshFolder(protectedPaths: Set<String>) {
        guard !isRunning, let page, page.isFolder else { return }
        begin(page.scope, roots: [page.scope], protectedPaths: protectedPaths, drill: true, refreshing: true)
    }

    func back() {
        guard canGoBack, let previous = history.popLast() else { return }
        tab = previous.tab
        show(previous.page)
    }

    func stop() {
        guard isRunning else { return }
        timing.stop()
        timingText = ""
        generation = UUID()
        scan?.cancel()
        consumer?.cancel()
        scan = nil
        consumer = nil
        runningScope = nil
        if let page {
            progress = page.totals
            status = "Stopped · Showing previous report"
        } else { status = "Stopped" }
    }

    private func show(_ result: Page) {
        page = result
        progress = result.totals
        status = result.totals.skipped == 0 ? "Complete" : "Partial report"
    }

    private func begin(_ scope: URL, roots: [URL], protectedPaths: Set<String>, drill: Bool,
                       inventoryDestination: URL? = nil, refreshing: Bool = false, showLargestFiles: Bool = false) {
        #if FIXTURE_QA
        guard !roots.isEmpty, roots.allSatisfy(FixtureVolumeScope.allows) else { return }
        #endif
        let id = UUID()
        generation = id
        runningScope = scope
        progress = nil
        status = "Scanning"
        exportError = nil
        let started = Date()
        timing.begin(scope: scope, isFullVolume: !drill)
        timingText = timing.update(files: 0, folders: 0)
        let (events, sink) = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(1))
        scan = Task.detached(priority: .utility) {
            defer { sink.finish() }
            var writer: ScanInventoryWriter?
            var writeError: String?
            if let inventoryDestination {
                do { writer = try ScanInventoryWriter(destination: inventoryDestination) }
                catch { sink.yield(.failedToStart(error.localizedDescription)); return }
            }
            // A full disk or failed export must not throw away the in-memory scan.
            defer { writer?.abort() }
            let record: ((ScanInventoryEntry) -> Void)? = writer == nil ? nil : { entry in
                guard let active = writer else { return }
                do { try active.append(entry) }
                catch {
                    active.abort()
                    writer = nil
                    writeError = error.localizedDescription
                }
            }
            let report = DriveFolderScan.run(roots: roots, protectedPaths: protectedPaths,
                                             excludedPaths: writer?.excludedPaths ?? [], inventory: record,
                                             cancelled: { Task.isCancelled }) {
                sink.yield(.update($0))
            }
            guard !Task.isCancelled, !report.cancelled else { return }
            if let active = writer {
                do { try active.finish(); writer = nil }
                catch { writeError = error.localizedDescription }
            }
            sink.yield(.finished(Page(id: id, scope: scope, report: report, started: started, finished: Date(),
                                      inventoryURL: writeError == nil ? inventoryDestination : nil, isFolder: drill),
                                 inventoryError: writeError))
        }
        consumer = Task { [weak self] in
            for await event in events {
                guard let self, generation == id, !Task.isCancelled else { return }
                switch event {
                case .update(let update):
                    progress = update
                    timingText = timing.update(files: update.files, folders: update.folders, skipped: update.skipped)
                case .failedToStart(let message):
                    timing.stop()
                    timingText = ""
                    status = page == nil ? "Scan not started" : "Scan not started · Showing previous report"
                    progress = page?.totals
                    exportError = "Choose a new inventory filename on a local disk with available space. \(message)"
                case .finished(let result, let inventoryError):
                    timing.finish(files: result.totals.files, folders: result.totals.folders, skipped: result.totals.skipped)
                    timingText = ""
                    if let inventoryError { exportError = "The inventory was not saved. Your scan report is available. \(inventoryError)" }
                    if refreshing {
                        if tab == .frames && result.report.frames.count == 0 { tab = .children }
                    } else if drill {
                        if let page {
                            history.append((page, tab))
                            if history.count > 6 { history.removeFirst() }
                        }
                        if showLargestFiles {
                            tab = .files
                        } else {
                            tab = tab == .frames && !result.report.renderFolders.isEmpty ? .frames : .children
                        }
                    } else {
                        history.removeAll()
                        tab = result.review.isEmpty ? .largest : .review
                    }
                    show(result)
                }
            }
            guard let self, generation == id else { return }
            if status == "Scanning" { status = "Stopped" }
            runningScope = nil
            scan = nil
            consumer = nil
        }
    }
}
