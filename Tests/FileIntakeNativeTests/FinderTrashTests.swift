import Foundation
import Testing
@testable import FileIntakeNativeActions

struct FinderTrashTests {
    @Test func unconfirmedNeverSends() async {
        let service = FinderTrashService { Issue.record("Unexpected send"); return 0 }
        await #expect(throws: FinderTrashError.confirmationRequired) {
            try await service.emptyTrash(confirmed: false)
        }
    }

    @MainActor @Test func confirmedSendsOffMainThread() async throws {
        let service = FinderTrashService {
            #expect(!Thread.isMainThread)
            return 0
        }
        try await service.emptyTrash(confirmed: true)
    }

    @Test func alreadyCancelledNeverSends() async {
        let service = FinderTrashService { Issue.record("Unexpected send"); return 0 }
        await #expect(throws: CancellationError.self) {
            try await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await service.emptyTrash(confirmed: true)
            }.value
        }
    }

    @Test func finderErrors() async {
        let cases: [(Int, FinderTrashError)] = [
            (-1743, .automationDenied), (-1744, .automationDenied), (-128, .cancelled),
            (-1712, .timedOut), (-600, .finderFailure(-600))
        ]
        for (status, expected) in cases {
            let service = FinderTrashService { status }
            await #expect(throws: expected) { try await service.emptyTrash(confirmed: true) }
        }
    }
}
