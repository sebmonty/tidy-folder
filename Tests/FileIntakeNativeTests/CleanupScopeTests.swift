import Foundation
import Testing
@testable import FileIntakeNativeActions
@testable import FileIntakeNativeApp
import FileIntakeNativeCore

@MainActor
struct CleanupScopeTests {
    private func fixture(_ body: (AppModel, URL, URL) async throws -> Void) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let input = root.appendingPathComponent("Input")
        let trash = root.appendingPathComponent(".Trash")
        let store = try FileActionStore(supportDirectory: root.appendingPathComponent("Store"))
        try fm.createDirectory(at: input, withIntermediateDirectories: false)
        try fm.createDirectory(at: trash, withIntermediateDirectories: false)
        for name in ["alpha", "beta"] {
            for suffix in ["-1", "-2"] {
                try Data(name.utf8).write(to: input.appendingPathComponent(name + suffix + ".txt"))
            }
        }
        let actions = FileActionService(store: store) { item in
            let destination = trash.appendingPathComponent(item.lastPathComponent)
            try fm.moveItem(at: item, to: destination)
            return destination
        }
        let model = AppModel(store: store, actions: actions)
        model.selectedRoot = input
        model.scanSelectedFolder()
        try await wait(model)
        model.selectedBucket = .duplicates
        #expect(model.duplicateCleanupPlan.pairs.count == 2)
        try await body(model, input, trash)
    }

    private func wait(_ model: AppModel) async throws {
        for _ in 0..<500 where model.isScanning || model.isCleaningDuplicates {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!model.isScanning && !model.isCleaningDuplicates)
    }

    @Test func filteredScopeAndSingletonAfterMove() async throws {
        try await fixture { model, _, trash in
            let original = model.duplicateCleanupPlan
            model.searchText = "alpha"
            #expect(!model.stillCurrent(original))
            let filtered = model.duplicateCleanupPlan
            #expect(filtered.pairs.count == 1)
            let pair = try #require(filtered.pairs.first)
            #expect(pair.copy.name.hasPrefix("alpha"))
            let check = try await DuplicateReviewView.verify(pair)
            model.moveDuplicateCopiesToTrash(filtered, checks: [pair.id: check])
            try await wait(model)
            #expect(model.errorMessage == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == [pair.copy.name])
            #expect(model.selectedRecord == nil)
            let kept = try #require(model.records.first { $0.id == pair.keeper.id })
            #expect(kept.duplicateGroupID == nil && kept.suggestedAction != .trash)
            #expect(model.duplicateGroups.count == 1)
            #expect(try model.store.loadHistory().entries.contains { $0.kind == .moveToTrash && $0.outcome == .confirmed })
        }
    }

    @Test func cleanupIsActionableAndPersonalLocksAreReversible() async throws {
        try await fixture { model, input, trash in
            let fm = FileManager.default
            for name in ["installer.dmg", "pack.zip", "wallet.zip", "notes.txt", "package-lock.json", "code.swift"] {
                try Data(name.utf8).write(to: input.appendingPathComponent(name))
            }
            let project = input.appendingPathComponent("Project")
            try fm.createDirectory(at: project, withIntermediateDirectories: false)
            try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
            model.scanSelectedFolder()
            try await wait(model)
            model.selectedBucket = .small
            #expect(model.filteredRecords.count == 4)
            #expect(model.summary.smallClutter == 4)
            #expect(model.filteredRecords.allSatisfy { $0.canTrashIndividually || $0.cleanupOpportunity == .extraCopy })
            model.selectedBucket = .automatic
            #expect(Set(model.filteredRecords.map(\.name)) == ["code.swift", "Project", "package-lock.json"])
            #expect(model.filteredRecords.first { $0.name == "Project" }?.isProjectFolder == true)
            model.selectedBucket = .neverDelete
            #expect(model.filteredRecords.isEmpty)
            model.selectedBucket = .cleanup
            let installer = try #require(model.filteredRecords.first { $0.name == "installer.dmg" })
            model.markNeverDelete(installer)
            #expect(model.summary.smallClutter == 3)
            #expect(model.filteredRecords.count == 3)
            model.selectedBucket = .neverDelete
            let locked = try #require(model.filteredRecords.first)
            #expect(locked.isUserLocked && model.canClearDecision(locked))
            model.clearDecision(locked)
            try await wait(model)
            #expect(model.filteredRecords.isEmpty)
            model.selectedBucket = .cleanup
            #expect(model.filteredRecords.contains { $0.id == installer.id && $0.canTrashIndividually })
            #expect(try fm.contentsOfDirectory(atPath: trash.path).isEmpty)
        }
    }

    @Test func decisionsPersistAndProtectEveryMarkedCopy() async throws {
        try await fixture { model, _, _ in
            let original = model.duplicateCleanupPlan
            let pair = try #require(original.pairs.first)
            model.keep(pair.copy)
            #expect(!model.stillCurrent(original))
            let other = try #require(model.records.first { $0.id == pair.keeper.id })
            model.markValuable(other)
            #expect(try model.store.loadProtectionState().keptPaths.contains(pair.copy.path))
            #expect(try model.store.loadProtectionState().valuablePaths.contains(other.path))
            model.scanSelectedFolder()
            try await wait(model)
            #expect(model.errorMessage == nil)
            #expect(model.duplicateCleanupPlan.groupCount == 1)
            #expect(!model.archiveCandidates.contains { $0.duplicateGroupID == pair.hash })
            #expect(model.duplicateGroups.first { $0.id == pair.hash }?.reclaimableBytes == 0)
        }
    }

    @Test func switchDuringScanInvalidatesPendingActions() async throws {
        try await fixture { model, _, trash in
            let plan = model.duplicateCleanupPlan
            let pair = try #require(plan.pairs.first)
            let checked = try await DuplicateReviewView.verify(pair)
            model.scanSelectedFolder()
            model.selectedRoot = trash
            #expect(!model.stillCurrent(plan))
            model.moveDuplicateCopiesToTrash(plan, checks: [pair.id: checked])
            model.moveToTrash(pair.keeper)
            try await Task.sleep(for: .milliseconds(40))
            #expect(!model.isScanning && model.records.isEmpty && model.selectedRecord == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
        }
    }

    @Test func replacementAfterReviewDoesNotLoseLastCopy() async throws {
        try await fixture { model, _, trash in
            let plan = model.duplicateCleanupPlan
            let pair = try #require(plan.pairs.first)
            let checked = try await DuplicateReviewView.verify(pair)
            try Data("changed keeper".utf8).write(to: URL(fileURLWithPath: pair.keeper.path), options: .atomic)
            model.moveDuplicateCopiesToTrash(plan, checks: [pair.id: checked])
            try await wait(model)
            #expect(model.errorMessage != nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
            #expect(FileManager.default.fileExists(atPath: pair.copy.path))
        }
    }
}
