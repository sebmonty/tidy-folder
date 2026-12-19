import Foundation
import Testing
import FileIntakeNativeActions
import FileIntakeNativeCore

struct ProtectionIntegrityTests {
    private func fixture(_ body: (FileActionStore, FileRecord, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try FileActionStore(supportDirectory: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("original.txt")
        try Data("fixture".utf8).write(to: source)
        let record = FileRecord(path: source.path, name: source.lastPathComponent,
            parentPath: root.path, sizeBytes: 7, modifiedAt: Date(), fileExtension: "txt",
            category: .other, sizeClass: .tiny, valueLevel: .valuable, suggestedAction: .keep, reasons: [])
        try body(store, record, root.appendingPathComponent("protection.json"))
        #expect(try Data(contentsOf: source) == Data("fixture".utf8))
    }

    @Test func neverDeleteSurvivesMarkValuableAndStaleRecord() throws {
        try fixture { store, record, _ in
            #expect(try store.loadProtectionState() == ProtectionState())
            _ = try store.markNeverDelete(path: record.path)
            _ = try store.markValuable(path: record.path)
            let reopened = try FileActionStore(supportDirectory: store.supportDirectory)
            let service = FileActionService(store: reopened)
            for operation: () throws -> URL? in [
                { try service.rename(record: record, to: "changed.txt") },
                { try service.moveToTrash(record: record) }
            ] {
                do {
                    _ = try operation()
                    Issue.record("Allowed a Never Delete action")
                } catch ProtectionIntegrityError.neverDelete(let path) {
                    #expect(path == record.path)
                }
            }
        }
    }

    @Test func invalidStateIsPreservedAndActionsFailClosed() throws {
        try fixture { store, record, stateURL in
            let service = FileActionService(store: store)
            func assertClosed() throws {
                let operations: [() throws -> Void] = [
                    { _ = try store.loadProtectionState() },
                    { _ = try store.markValuable(path: record.path) },
                    { _ = try store.markNeverDelete(path: record.path) },
                    { _ = try service.rename(record: record, to: "changed.txt") },
                    { _ = try service.moveToTrash(record: record) }
                ]
                for operation in operations {
                    do {
                        try operation()
                        Issue.record("Allowed operation with unavailable state")
                    } catch ProtectionIntegrityError.unavailable(let url, _) {
                        #expect(url == stateURL)
                    }
                }
            }
            for invalid in [Data(), Data("{".utf8), Data("{}".utf8)] {
                try invalid.write(to: stateURL)
                try assertClosed()
                #expect(try Data(contentsOf: stateURL) == invalid)
            }
            try FileManager.default.removeItem(at: stateURL)
            try FileManager.default.createDirectory(at: stateURL, withIntermediateDirectories: false)
            try assertClosed()
            #expect(!FileManager.default.fileExists(atPath: store.supportDirectory.appendingPathComponent("actions.jsonl").path))
        }
    }
}
