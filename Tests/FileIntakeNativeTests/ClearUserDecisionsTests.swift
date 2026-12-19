import FileIntakeNativeActions
import FileIntakeNativeCore
import Foundation
import Testing

struct ClearUserDecisionsTests {
    private func fixture(name: String = "sample.txt",
                         _ body: (FileActionStore, FileRecord, URL) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let store = try FileActionStore(supportDirectory: root.appendingPathComponent("support"))
        let file = root.appendingPathComponent(name)
        try Data("fixture".utf8).write(to: file)
        try body(store, FileScanner().record(for: file), file)
        #expect(try Data(contentsOf: file) == Data("fixture".utf8))
    }

    @Test func clearsOnlyExactMarksAndRecordsOneConfirmedEvent() throws {
        try fixture { store, record, file in
            _ = try store.markNeverDelete(path: record.parentPath)
            _ = try store.markValuable(path: record.path + ".backup")
            let others = try store.markValuable(path: record.path.uppercased())
            try FileActionService(store: store).keep(record: record)
            let expected = try store.markNeverDelete(record: record)
            let updated = try store.clearUserDecisions(record: record, expected: expected)
            #expect(updated == others)
            let reopened = try FileActionStore(supportDirectory: store.supportDirectory)
            #expect(try reopened.loadProtectionState() == others)
            #expect(try FileScanner().record(for: file).scanIdentity == record.scanIdentity)
            let entries = try reopened.loadHistory().entries.filter { $0.kind == .clearUserDecisions }
            #expect(entries.count == 1)
            #expect(entries.first?.originalPath == record.path)
            #expect(entries.first?.outcome == .confirmed)
            #expect(entries.first?.note == "Keep, Valuable, Never Delete")
            #expect(throws: ReceiptError.stale) {
                try reopened.clearUserDecisions(record: record, expected: updated)
            }
            #expect(try reopened.loadProtectionState() == others)
        }
    }

    @Test func rejectsChangedSnapshotAndReplacedFile() throws {
        try fixture { store, record, file in
            let expected = try store.markValuable(record: record)
            let other = try FileActionStore(supportDirectory: store.supportDirectory)
            let current = try other.markNeverDelete(path: record.path + ".other")
            #expect(throws: ReceiptError.stale) {
                try store.clearUserDecisions(record: record, expected: expected)
            }
            try Data("fixture".utf8).write(to: file, options: .atomic)
            #expect(throws: ReceiptError.stale) {
                try store.clearUserDecisions(record: record, expected: current)
            }
            #expect(try store.loadProtectionState() == current)
            let history = try store.loadHistory()
            #expect(!history.entries.contains { $0.kind == .clearUserDecisions })
        }
    }

    @Test func automaticProtectionSurvivesReset() throws {
        try fixture(name: "source.swift") { store, record, file in
            #expect(record.valueLevel == .neverDelete)
            let expected = try store.markNeverDelete(record: record)
            let updated = try store.clearUserDecisions(record: record, expected: expected)
            #expect(updated == ProtectionState())
            let rescanned = try FileScanner().record(for: file)
            #expect(rescanned.valueLevel == .neverDelete)
            #expect(rescanned.suggestedAction == .protect)
        }
    }

    @Test func unavailableHistoryLeavesKeepIntact() throws {
        try fixture { store, record, _ in
            try FileActionService(store: store).keep(record: record)
            let expected = try store.loadProtectionState()
            let ledger = store.supportDirectory.appendingPathComponent("actions.jsonl")
            try FileManager.default.moveItem(at: ledger, to: ledger.appendingPathExtension("backup"))
            try FileManager.default.createDirectory(at: ledger, withIntermediateDirectories: false)
            #expect(throws: (any Error).self) {
                try store.clearUserDecisions(record: record, expected: expected)
            }
            #expect(try store.loadProtectionState() == expected)
        }
    }
}
