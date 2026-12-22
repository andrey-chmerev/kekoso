import Foundation

/// Проверка доступа не должна запускать генерацию. Клиенты профилей получают
/// тот же ключ только после успешной проверки и записи в Связку ключей.
nonisolated struct ProviderConnections: Sendable {
    let claudeKey: any APIKeyStoring
    let localKey: any APIKeyStoring
    let account: @Sendable (RewriteProvider, Bool) async throws -> Bool
    let checkKey: @Sendable (RewriteProvider, String?) async throws -> Void

    static var preview: Self {
        Self(claudeKey: MemoryAPIKeyStore(), localKey: MemoryAPIKeyStore(),
             account: { _, _ in false }, checkKey: { _, _ in throw RewriteFailure.unavailable })
    }

    func store(_ provider: RewriteProvider) -> (any APIKeyStoring)? {
        switch provider {
        case .claude: claudeKey
        case .omlx: localKey
        default: nil
        }
    }

    func verify(_ provider: RewriteProvider, draft: String) async throws {
        guard let store = store(provider) else { throw RewriteFailure.unavailable }
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = value.isEmpty ? try store.read() : value
        if provider == .claude, token?.isEmpty != false { throw RewriteFailure.missingKey }
        try await checkKey(provider, token)
        try Task.checkCancellation()
        if !value.isEmpty { try store.write(value) }
    }

    static func checkAccess(_ provider: RewriteProvider, key: String?) async throws {
        switch provider {
        case .omlx:
            _ = try await OMLXClient(key: MemoryAPIKeyStore(storedKey: key)).models()
        case .claude:
            guard let key, !key.isEmpty else { throw RewriteFailure.missingKey }
            guard let url = URL(string: "https://api.anthropic.com/v1/models?limit=1") else {
                throw RewriteFailure.unavailable
            }
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            let (_, response) = try await session.data(for: request, delegate: NoRedirect())
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: return
            case 401, 403: throw RewriteFailure.missingKey
            default: throw RewriteFailure.unavailable
            }
        default: throw RewriteFailure.unavailable
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
