import Foundation

public enum FinderTrashError: LocalizedError, Equatable {
    case confirmationRequired, automationDenied, cancelled, timedOut
    case finderFailure(Int)

    public var errorDescription: String? {
        switch self {
        case .confirmationRequired: "Confirm before emptying Finder Trash."
        case .automationDenied: "Finder Automation access is unavailable. Check System Settings > Privacy & Security > Automation."
        case .cancelled: "Emptying Finder Trash was cancelled."
        case .timedOut: "Finder did not reply in time. Check Trash before trying again."
        case .finderFailure(let code): "Finder could not confirm that Trash was emptied (error \(code))."
        }
    }

    fileprivate init(status: Int) {
        switch status {
        case -1743, -1744: self = .automationDenied
        case -128: self = .cancelled
        case -1712: self = .timedOut
        default: self = .finderFailure(status)
        }
    }
}

public struct FinderTrashService: Sendable {
    private let send: @Sendable () throws -> Int

    public init() { send = Self.sendToFinder }

    init(send: @escaping @Sendable () throws -> Int) { self.send = send }

    /// Pass true only after explicit user confirmation. Cancellation cannot recall a sent event.
    public func emptyTrash(confirmed: Bool) async throws {
        guard confirmed else { throw FinderTrashError.confirmationRequired }
        try Task.checkCancellation()
        let cancellation = Progress(totalUnitCount: 1)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    reply.resume(with: Result {
                        guard !cancellation.isCancelled else { throw CancellationError() }
                        let status = try send()
                        guard status == 0 else { throw FinderTrashError(status: status) }
                    })
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    private static func sendToFinder() throws -> Int {
        // Finder.sdef: 'fndr'/'empt', with no direct object or optional parameters.
        let event = NSAppleEventDescriptor(eventClass: 0x666E6472, eventID: 0x656D7074,
            targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder"),
            returnID: -1, transactionID: 0)
        do {
            let reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 120)
            return Int(reply.paramDescriptor(forKeyword: 0x6572726E)?.int32Value ?? 0) // 'errn'
        } catch let error as NSError where error.domain == NSOSStatusErrorDomain {
            return error.code
        }
    }
}
