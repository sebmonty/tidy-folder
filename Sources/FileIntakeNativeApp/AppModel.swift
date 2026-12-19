import AppKit
import Foundation
import SwiftUI
import FileIntakeNativeActions
import FileIntakeNativeCore

struct DuplicateCleanupPlan: Identifiable {
    struct Pair: Identifiable, Equatable, Sendable {
        let keeper: FileRecord
        let copy: FileRecord
        let hash: String
        var id: String { copy.id }
    }

    let id = UUID()
    let generation: UUID
    let pairs: [Pair]
    var groupCount: Int { Set(pairs.map(\.hash)).count }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var selectedRoot: URL? {
        didSet { resetFolderReview() }
    }
    @Published var includeSubfolders = true
    @Published private(set) var scannedSubfolders: Bool?
    @Published private(set) var exceededReviewLimit: Int?
    @Published var findDuplicates = true
    @Published var suggestScreenshotNames = true
    @Published var selectedBucket: ReviewBucket = .all
    @Published var searchText = ""
    @Published var isScanning = false
    @Published private(set) var isMovingDuplicateCopiesToTrash = false
    @Published var isEmptyingTrash = false
    var isCleaningDuplicates: Bool { isMovingDuplicateCopiesToTrash }
    @Published var scanStatus = "Choose a folder to begin."
    @Published var result: ScanResult?
    @Published var selectedRecordID: FileRecord.ID?
    @Published var errorMessage: String?

    private var generation = UUID()
    private var scanTask: Task<Void, Never>?
    let store: FileActionStore
    private let actions: FileActionService
    private let scanner: FileScanner
    private var protectionState: ProtectionState

    init(store supplied: FileActionStore? = nil, actions suppliedActions: FileActionService? = nil,
         scanner: FileScanner = FileScanner()) {
        self.scanner = scanner
        do {
            let store = try supplied ?? FileActionStore()
            self.store = store
            self.actions = suppliedActions ?? FileActionService(store: store)
            do {
                self.protectionState = try store.loadProtectionState()
            } catch {
                self.protectionState = ProtectionState()
                self.errorMessage = "Could not read file protection: \(error.localizedDescription)"
            }
        } catch {
            fatalError("Could not create action store: \(error)")
        }
    }

    var records: [FileRecord] {
        result?.records ?? []
    }

    var duplicateGroups: [DuplicateGroup] {
        result?.duplicateGroups ?? []
    }

    var summary: ScanSummary {
        result?.summary ?? ScanSummary()
    }

    var selectedRecord: FileRecord? {
        if let selectedRecordID, let record = records.first(where: { $0.id == selectedRecordID }),
           isVisible(record) { return record }
        return filteredRecords.first
    }

    func isProtected(_ record: FileRecord) -> Bool {
        record.blocksTrash
    }

    func canClearDecision(_ record: FileRecord) -> Bool {
        record.scanIdentity != nil && !record.isPackage && !record.tags.contains("appStorage") &&
            (protectionState.neverDeletePaths.contains(record.path) ||
             protectionState.valuablePaths.contains(record.path) || protectionState.keptPaths.contains(record.path))
    }

    func clearDecision(_ record: FileRecord) {
        guard current(record), canClearDecision(record) else { return }
        do {
            protectionState = try store.clearUserDecisions(record: record, expected: protectionState)
            scanSelectedFolder()
        } catch {
            invalidateScan()
            scanStatus = "Check saved decisions and rescan."
            errorMessage = error.localizedDescription
        }
    }

    var archiveCandidates: [FileRecord] {
        filteredRecords.filter { !isProtected($0) && !$0.isPackage && $0.scanIdentity != nil }
    }

    var duplicateCleanupPlan: DuplicateCleanupPlan {
        let byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var pairs: [DuplicateCleanupPlan.Pair] = []
        for group in duplicateGroups {
            guard let first = group.fileIDs.first, let keeper = byID[first],
                  keeper.scanIdentity != nil else { continue }
            for id in group.fileIDs.dropFirst() {
                guard let copy = byID[id], isVisible(copy), !isProtected(copy),
                      copy.suggestedAction == .trash, copy.scanIdentity != nil else { continue }
                pairs.append(.init(keeper: keeper, copy: copy, hash: group.id))
            }
        }
        return DuplicateCleanupPlan(generation: generation, pairs: pairs)
    }

    private func isVisible(_ record: FileRecord) -> Bool {
        guard matchesBucket(record) else { return false }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || record.name.localizedCaseInsensitiveContains(query)
            || record.parentPath.localizedCaseInsensitiveContains(query)
            || record.reasons.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    var filteredRecords: [FileRecord] {
        records.filter { isVisible($0) }.sorted { lhs, rhs in
            if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
            return lhs.path < rhs.path
        }
    }

    func chooseFolder() {
        guard !isMovingDuplicateCopiesToTrash else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Folder"
        panel.message = "Choose a folder to scan. Nothing changes until you approve an action."
        if panel.runModal() == .OK {
            selectedRoot = panel.url
            scanStatus = "Ready to scan \(panel.url?.lastPathComponent ?? "folder")."
        }
    }

    func folderReviewProtections() -> Set<String> {
        do {
            protectionState = try store.loadProtectionState()
            return protectionState.neverDeletePaths.union(protectionState.valuablePaths).union(protectionState.keptPaths).union([store.supportDirectory.path])
        } catch {
            errorMessage = "Cleanup suggestions are unavailable because protection settings could not be read. Folder sizes can still be scanned."
            return ["/"]
        }
    }

    func prepareFolderReview(_ url: URL) -> Bool {
        guard !isScanning, !isCleaningDuplicates else { return false }
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else {
            errorMessage = "This folder is no longer available."
            return false
        }
        selectedRoot = url
        scanStatus = "Ready to review \(url.lastPathComponent). Choose Scan Folder to analyze its files."
        return true
    }

    func chooseDownloads() {
        guard !isMovingDuplicateCopiesToTrash else { return }
        selectedRoot = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        scanStatus = "Ready to scan Downloads."
    }

    func chooseDesktop() {
        guard !isMovingDuplicateCopiesToTrash else { return }
        selectedRoot = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        scanStatus = "Ready to scan Desktop."
    }

    private func resetFolderReview() {
        invalidateScan()
        includeSubfolders = true
        searchText = ""
        selectedBucket = .all
    }

    private func invalidateScan() {
        generation = UUID()
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
        result = nil
        scannedSubfolders = nil
        exceededReviewLimit = nil
        selectedRecordID = nil
    }

    func stopScan() {
        guard isScanning else { return }
        invalidateScan()
        scanStatus = "Scan stopped."
    }

    func scanIncludingSubfolders() {
        guard !isScanning, !isCleaningDuplicates, selectedRoot != nil else { return }
        includeSubfolders = true
        scanSelectedFolder()
    }

    func scanSelectedFolder() {
        guard !isScanning, !isCleaningDuplicates, let selectedRoot else { return }
        invalidateScan()
        do { protectionState = try store.loadProtectionState() }
        catch {
            errorMessage = error.localizedDescription
            scanStatus = "Cannot check file protection."
            return
        }
        isScanning = true
        scanStatus = includeSubfolders ? "Scanning folder and subfolders…" : "Scanning top level only…"
        errorMessage = nil
        let token = generation
        let options = ScanOptions(includeSubfolders: includeSubfolders, findDuplicates: findDuplicates,
                                  suggestScreenshotNames: suggestScreenshotNames)
        let protected = protectionState.neverDeletePaths
        let storage = store.supportDirectory.path
        let valuable = protectionState.valuablePaths
        let kept = protectionState.keptPaths
        scanTask = Task.detached(priority: .userInitiated) { [scanner] in
            do {
                let scan = try scanner.scan(root: selectedRoot, options: options, protectedPaths: protected,
                                            valuablePaths: valuable, keptPaths: kept, appStoragePath: storage,
                                            cancelled: { Task.isCancelled })
                await MainActor.run {
                    guard token == self.generation else { return }
                    self.result = scan
                    self.scannedSubfolders = options.includeSubfolders
                    let scope = options.includeSubfolders ? "Including subfolders" : "Top level only"
                    self.scanStatus = "\(scope) · \(scan.summary.totalFiles.formatted()) items"
                    self.isScanning = false
                    self.scanTask = nil
                }
            } catch {
                await MainActor.run {
                    guard token == self.generation else { return }
                    if case FileScanError.scopeTooLarge(let limit) = error {
                        self.exceededReviewLimit = limit
                        self.scanStatus = "File review limit reached."
                    } else {
                        self.errorMessage = error.localizedDescription
                        self.scanStatus = "Scan failed."
                    }
                    self.isScanning = false
                    self.scanTask = nil
                }
            }
        }
    }

    private func current(_ record: FileRecord) -> Bool {
        !isScanning && !isCleaningDuplicates && records.contains(record) && isVisible(record)
    }

    func select(_ record: FileRecord) {
        selectedRecordID = record.id
    }

    func markValuable(_ record: FileRecord) {
        guard current(record) else { return }
        do {
            protectionState = try store.markValuable(record: record)
            updateRecord(record.id) {
                if !$0.tags.contains("valuable") { $0.tags.append("valuable") }
                if $0.valueLevel == .neverDelete || protectionState.neverDeletePaths.contains($0.path) {
                    $0.valueLevel = .neverDelete
                    $0.suggestedAction = .protect
                } else {
                    $0.valueLevel = .valuable
                    $0.suggestedAction = .keep
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func markNeverDelete(_ record: FileRecord) {
        guard current(record) else { return }
        do {
            protectionState = try store.markNeverDelete(record: record)
            updateRecord(record.id) {
                $0.valueLevel = .neverDelete
                $0.suggestedAction = .protect
                if !$0.tags.contains("protected") { $0.tags.append("protected") }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func keep(_ record: FileRecord) {
        guard current(record) else { return }
        do {
            try actions.keep(record: record)
            protectionState = try store.loadProtectionState()
            updateRecord(record.id) {
                if $0.valueLevel != .neverDelete { $0.suggestedAction = .keep }
                if !$0.tags.contains("kept") { $0.tags.append("kept") }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func rename(_ record: FileRecord, to newName: String) {
        guard current(record) else { return }
        guard record.valueLevel != .neverDelete else {
            errorMessage = record.reviewGuidance
            return
        }
        do {
            _ = try actions.rename(record: record, to: newName)
            scanSelectedFolder()
        } catch {
            invalidateScan()
            scanStatus = "Check the rename in History and rescan."
            errorMessage = error.localizedDescription
        }
    }

    func moveToTrash(_ record: FileRecord) {
        guard current(record) else { return }
        guard !isEmptyingTrash, record.canTrashIndividually else {
            errorMessage = "Protected items cannot be trashed. Use Review Copies for duplicates."
            return
        }
        do {
            _ = try actions.moveToTrash(record: record)
            removeRecord(record.id)
            scanStatus = "Moved \(record.name) to Trash."
        } catch {
            invalidateScan()
            scanStatus = "Check the move in History and rescan."
            errorMessage = error.localizedDescription
        }
    }

    func stillCurrent(_ plan: DuplicateCleanupPlan) -> Bool {
        !isScanning && !isCleaningDuplicates && !isEmptyingTrash &&
            plan.generation == generation && plan.pairs == duplicateCleanupPlan.pairs
    }

    func moveDuplicateCopiesToTrash(_ plan: DuplicateCleanupPlan, checks: [String: DuplicateRevalidation]) {
        guard stillCurrent(plan), !checks.isEmpty else {
            errorMessage = "The review changed. Review the current copies again."
            return
        }
        isMovingDuplicateCopiesToTrash = true
        Task {
            defer { isMovingDuplicateCopiesToTrash = false }
            var removed = Set<String>()
            var failures: [String] = []
            for pair in plan.pairs {
                guard let check = checks[pair.id] else { continue }
                do {
                    _ = try actions.moveToTrash(record: pair.copy, revalidation: check)
                    removed.insert(pair.id)
                } catch ReceiptError.incomplete, ReceiptError.uncertain {
                    invalidateScan()
                    scanStatus = "Stopped after \(removed.count) confirmed moves."
                    errorMessage = "\(pair.copy.path): outcome uncertain. Check Finder and History before rescanning."
                    return
                } catch {
                    failures.append("\(pair.copy.name): \(error.localizedDescription)")
                }
                scanStatus = "Moved \(removed.count) of \(checks.count) to Trash."
                await Task.yield()
            }
            if !removed.isEmpty { removeRecords(removed) }
            scanStatus = "Moved \(removed.count) to Trash. \(failures.count) skipped."
            if !failures.isEmpty { errorMessage = failures.prefix(5).joined(separator: "\n") }
        }
    }

    func recordArchive(_ record: FileRecord, destination: URL) {
        do { try store.recordArchiveCopy(record: record, destination: destination) }
        catch { errorMessage = "Copy verified, but history could not be written: \(error.localizedDescription)" }
    }

    func reveal(_ record: FileRecord) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.path)])
    }

    func records(for group: DuplicateGroup) -> [FileRecord] {
        let ids = Set(group.fileIDs)
        return records.filter { ids.contains($0.id) }.sorted { $0.modifiedAt < $1.modifiedAt }
    }

    private func matchesBucket(_ record: FileRecord) -> Bool {
        switch selectedBucket {
        case .all:
            true
        case .cleanup:
            record.cleanupOpportunity != nil
        case .duplicates:
            record.duplicateGroupID != nil
        case .large:
            record.sizeClass == .large || record.sizeClass == .huge
        case .small:
            record.isSmallClutter
        case .valuable:
            record.valueLevel == .valuable || record.valueLevel == .likelyValuable
        case .neverDelete:
            record.isUserLocked
        case .automatic:
            !record.isUserLocked && !record.tags.contains("kept") && !record.tags.contains("valuable") &&
                (record.blocksTrash || record.isPackage || record.scanIdentity == nil)
        case .screenshots:
            record.category == .screenshot
        case .downloads:
            record.category == .download || record.category == .installer || record.category == .archive
        }
    }

    private func updateRecord(_ id: FileRecord.ID, mutate: (inout FileRecord) -> Void) {
        guard var result, let index = result.records.firstIndex(where: { $0.id == id }) else {
            return
        }
        mutate(&result.records[index])
        refreshGroups(result)
    }

    private func removeRecord(_ id: FileRecord.ID) {
        removeRecords([id])
    }

    private func removeRecords(_ ids: Set<FileRecord.ID>) {
        guard var result else { return }
        result.records.removeAll { ids.contains($0.id) }
        refreshGroups(result)
        selectedRecordID = nil
    }

    private func refreshGroups(_ scan: ScanResult) {
        var result = scan
        for i in result.records.indices where result.records[i].duplicateGroupID != nil {
            result.records[i].duplicateGroupID = nil
            result.records[i].tags.removeAll { $0 == "duplicate" }
            result.records[i].reasons.removeAll { $0 == "matches another file by SHA256" }
            if result.records[i].suggestedAction == .trash { result.records[i].suggestedAction = .review }
        }
        (result.records, result.duplicateGroups) = DuplicateDetector.annotateDuplicates(in: result.records)
        result.summary = makeUpdatedSummary(records: result.records, duplicateGroups: result.duplicateGroups)
        self.result = result
    }

    private func makeUpdatedSummary(records: [FileRecord], duplicateGroups: [DuplicateGroup]) -> ScanSummary {
        ScanSummary(
            totalFiles: records.count,
            totalBytes: records.reduce(0) { $0 + $1.sizeBytes },
            duplicateGroups: duplicateGroups.count,
            duplicateBytes: duplicateGroups.reduce(0) { $0 + $1.reclaimableBytes },
            largeFiles: records.filter { $0.sizeClass == .large || $0.sizeClass == .huge }.count,
            smallClutter: records.filter(\.isSmallClutter).count,
            screenshotsToRename: records.filter { $0.suggestedName != nil }.count,
            valuableFiles: records.filter { $0.valueLevel == .valuable || $0.valueLevel == .likelyValuable }.count,
            neverDeleteFiles: records.filter(\.isUserLocked).count
        )
    }
}
