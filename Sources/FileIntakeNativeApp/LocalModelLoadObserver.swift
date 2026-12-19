import CFNetwork
import FileIntakeNativeCore
import Foundation

enum LocalModelLoadObserver {
    private static let key = "localModels.loadedDays.v1"
    private static let endpoint = URL(string: "http://127.0.0.1:11434/api/ps")!

    @MainActor
    static func history(today: Int, adding matches: Set<String> = []) -> LocalModelObservations {
        let defaults = UserDefaults.standard
        let saved = defaults.dictionary(forKey: key) as? [String: [Int]] ?? [:]
        var history = LocalModelObservations(saved: saved, today: today)
        history.record(matches, today: today)
        if saved != history.daysByName {
            defaults.set(history.daysByName, forKey: key)
        }
        return history
    }

    final class LocalOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    static func sample(scanned: Set<String>) async throws -> Set<String> {
        guard !scanned.isEmpty else { return [] }
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 8
        config.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: false,
            kCFNetworkProxiesHTTPSEnable as String: false,
            kCFNetworkProxiesSOCKSEnable as String: false,
            kCFNetworkProxiesProxyAutoConfigEnable as String: false,
            kCFNetworkProxiesProxyAutoDiscoveryEnable as String: false
        ]
        let session = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            let (bytes, response) = try await session.bytes(from: endpoint)
            guard let http = response as? HTTPURLResponse, http.url == endpoint, http.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 512 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            return try LocalModelObservations.matches(in: data, scanned: scanned)
        } onCancel: {
            session.invalidateAndCancel()
        }
    }
}
