import Foundation
import Testing
import FileIntakeNativeCore
@testable import FileIntakeNativeActions

struct ActionReceiptTests {
    private struct Fixture {
        let root: URL
        let store: FileActionStore
        let file: URL
        let trash: URL
        let record: FileRecord
        var ledger: URL { store.supportDirectory.appendingPathComponent("actions.jsonl") }

        init(root: URL) throws {
            self.root = root
            store = try FileActionStore(supportDirectory: root.appendingPathComponent("support"))
            file = root.appendingPathComponent("items/sample.txt")
            trash = root.appendingPathComponent(".Trash/sample.txt")
            for url in [file, trash] {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try Data("sample".utf8).write(to: file)
            record = try FileScanner().record(for: file)
        }

        var blocked: FileActionService {
            FileActionService(store: store) { _ in
                Issue.record("Unexpected move")
                throw CocoaError(.fileWriteNoPermission)
            }
        }

        func simulateMove() throws -> FileActionLedgerEntry {
            let service = FileActionService(store: store) { url in
                let history = try store.loadHistory()
                #expect(history.entries.first?.outcome == .unknown)
                #expect(try String(contentsOf: ledger, encoding: .utf8).contains("\"intent\""))
                try FileManager.default.moveItem(at: url, to: trash)
                return trash
            }
            #expect(try service.moveToTrash(record: record) == trash)
            let history = try store.loadHistory()
            #expect(history.entries.count == 1)
            let row = try #require(history.entries.first)
            #expect(row.outcome == .confirmed)
            #expect(row.sizeBytes == 6)
            #expect(row.allocatedBytes == record.allocatedBytes)
            #expect(row.observedFreeSpaceChange != nil)
            return row
        }
    }

    private func fixture(_ body: (Fixture) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(Fixture(root: root))
    }

    @Test func restoreVerifiedMoveAfterReopen() throws {
        try fixture { f in
            let row = try f.simulateMove()
            let reopened = try FileActionStore(supportDirectory: f.store.supportDirectory)
            #expect(reopened.canRestore(row))
            #expect(try reopened.restore(entryID: row.id).path == f.file.path)
            #expect(try Data(contentsOf: f.file) == Data("sample".utf8))
            #expect(!reopened.canRestore(row))
            #expect(throws: ReceiptError.self) { try reopened.restore(entryID: row.id) }
            #expect(try reopened.loadHistory().search("restore").first?.restoredEntryID == row.id)
        }
    }

    @Test func restoreRefusesOverwriteAndReplacedTrashItem() throws {
        try fixture { f in
            let row = try f.simulateMove()
            try Data("new".utf8).write(to: f.file)
            #expect(throws: ReceiptError.self) { try f.store.restore(entryID: row.id) }
            #expect(try Data(contentsOf: f.file) == Data("new".utf8))
            try FileManager.default.moveItem(at: f.file, to: f.root.appendingPathComponent("new"))
            try Data("sample".utf8).write(to: f.trash, options: .atomic)
            #expect(!f.store.canRestore(row))
            #expect(throws: ReceiptError.self) { try f.store.restore(entryID: row.id) }
        }
    }

    @Test func replacedParentCannotReceiveRestore() throws {
        try fixture { f in
            let row = try f.simulateMove()
            let parent = f.file.deletingLastPathComponent()
            try FileManager.default.moveItem(at: parent, to: f.root.appendingPathComponent("old"))
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
            #expect(!f.store.canRestore(row))
            #expect(throws: ReceiptError.unavailable) { try f.store.restore(entryID: row.id) }
            #expect(try Data(contentsOf: f.trash) == Data("sample".utf8))
        }
    }

    @Test func incompleteLedgerStillHasTheConfirmedSessionReceipt() throws {
        try fixture { f in
            let service = FileActionService(store: f.store) { url in
                try FileManager.default.moveItem(at: url, to: f.trash)
                try FileManager.default.moveItem(at: f.ledger, to: f.root.appendingPathComponent("rotated"))
                try FileManager.default.createDirectory(at: f.ledger, withIntermediateDirectories: false)
                return f.trash
            }
            #expect(throws: ReceiptError.incomplete) { try service.moveToTrash(record: f.record) }
            let rows = try f.store.loadHistory().entries
            #expect(rows.count == 1)
            #expect(rows.first?.outcome == .confirmed)
        }
    }

    @Test func unavailableIntentStopsMove() throws {
        try fixture { f in
            try FileManager.default.createDirectory(at: f.ledger, withIntermediateDirectories: false)
            #expect(throws: (any Error).self) { try f.blocked.moveToTrash(record: f.record) }
            #expect(try Data(contentsOf: f.file) == Data("sample".utf8))
        }
    }

    @Test func failureAndUncertainOutcomes() throws {
        try fixture { f in
            let failing = FileActionService(store: f.store) { _ in throw CocoaError(.fileWriteNoPermission) }
            #expect(throws: CocoaError.self) { try failing.moveToTrash(record: f.record) }
            let uncertain = FileActionService(store: f.store) { url in
                try FileManager.default.moveItem(at: url, to: f.trash)
                return nil
            }
            #expect(throws: ReceiptError.uncertain) { try uncertain.moveToTrash(record: f.record) }
            let history = try f.store.loadHistory()
            #expect(history.entries.map(\.outcome) == [.unknown, .failed])
            #expect(history.entries.allSatisfy { !f.store.canRestore($0) })
        }
    }

    @Test func staleRecordsAndStaleDuplicateChecks() throws {
        try fixture { f in
            var missing = f.record
            missing.scanIdentity = nil
            #expect(throws: ReceiptError.stale) { try f.blocked.rename(record: missing, to: "other") }
            let keeper = f.root.appendingPathComponent("keeper")
            try FileManager.default.copyItem(at: f.file, to: keeper)
            let check = try DuplicateRevalidation(keeper: keeper.path, copy: f.file.path,
                                                  expectedHash: #require(f.record.contentHash))
            try Data("change".utf8).write(to: keeper)
            #expect(throws: (any Error).self) { try f.blocked.moveToTrash(record: f.record, revalidation: check) }
            #expect(try f.store.loadHistory().entries.first?.outcome == .failed)
            try Data("sample".utf8).write(to: f.file, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: f.record.modifiedAt], ofItemAtPath: f.file.path)
            #expect(throws: ReceiptError.stale) { try f.blocked.moveToTrash(record: f.record) }
            #expect(throws: ReceiptError.stale) { try f.blocked.keep(record: f.record) }
            #expect(throws: ReceiptError.stale) { try f.store.markValuable(record: f.record) }
        }
    }

    @Test func durableDecisionsMigrateOnRename() throws {
        try fixture { f in
            let oldState = Data(#"{"valuablePaths":[],"neverDeletePaths":[]}"#.utf8)
            try oldState.write(to: f.store.supportDirectory.appendingPathComponent("protection.json"))
            try f.blocked.keep(record: f.record)
            #expect(throws: ReceiptError.protectedPath) { try f.blocked.moveToTrash(record: f.record) }
            _ = try f.store.markValuable(record: f.record)
            let destination = try f.blocked.rename(record: f.record, to: "new.txt")
            let state = try FileActionStore(supportDirectory: f.store.supportDirectory).loadProtectionState()
            #expect(state.keptPaths == [destination.path])
            #expect(state.valuablePaths == [destination.path])
            let renamed = try FileScanner().record(for: destination)
            #expect(throws: ReceiptError.protectedPath) { try f.blocked.moveToTrash(record: renamed) }
        }
    }

    @Test func protectionIncludesAncestorsDescendantsAndOwnStorage() throws {
        try fixture { f in
            let dir = try FileScanner().record(for: f.file.deletingLastPathComponent())
            _ = try f.store.markNeverDelete(path: f.record.path)
            #expect(throws: ProtectionIntegrityError.self) { try f.blocked.rename(record: dir, to: "changed") }
            let ledger = try FileScanner().record(for: f.ledger)
            #expect(throws: ReceiptError.protectedPath) { try f.blocked.moveToTrash(record: ledger) }
        }
        try fixture { f in
            _ = try f.store.markValuable(path: f.record.parentPath)
            #expect(throws: ReceiptError.protectedPath) { try f.blocked.moveToTrash(record: f.record) }
            #expect(throws: ReceiptError.protectedPath) { try f.blocked.rename(record: f.record, to: "changed") }
        }
    }

    @Test func searchCombinesLegacyAndSessionReceiptsWithDamagedRows() throws {
        try fixture { f in
            let old = FileActionLedgerEntry(kind: .keep, originalPath: "/legacy/path")
            try (f.store.encoder.encode(old) + Data("\n{".utf8)).write(to: f.ledger)
            try f.store.recordFinderOutcome(.intent, beforeBytes: 100)
            try f.store.recordFinderOutcome(.confirmed, afterBytes: 70, note: "Finder replied")
            try f.store.recordArchiveCopy(record: f.record, destination: f.root.appendingPathComponent("external"))
            let history = try f.store.loadHistory()
            #expect(history.entries.count == 3)
            #expect(history.unreadableCount == 1)
            #expect(history.search("LEGACY").first?.id == old.id)
            #expect(history.search("external").first?.kind == .archiveCopy)
            #expect(history.search("finder replied").first?.observedFreeSpaceChange == -30)
            try FileManager.default.moveItem(at: f.ledger, to: f.root.appendingPathComponent("rotated"))
            let reopened = try FileActionStore(supportDirectory: f.store.supportDirectory)
            #expect(try reopened.loadHistory().entries.count == 2)
        }
    }
}
