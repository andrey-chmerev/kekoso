import Foundation

/// Локальный профиль никогда не переключается на сетевого провайдера.
nonisolated struct OMLXClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    let key: any APIKeyStoring
    private let send: Transport

    init(key: any APIKeyStoring, send: @escaping Transport = { try await OMLXClient.perform($0) }) {
        self.key = key
        self.send = send
    }

    private struct Model: Decodable {
        let id: String
        let modelType: String?
    }

    private struct Catalog: Decodable { let data: [Model] }

    private struct Chat: Encodable {
        let model: String
        let messages: [OpenRouterChatMessage]
        let stream = false
        let reasoningEffort: String?
        let chatTemplateKwargs: [String: Bool]
    }

    func models() async throws -> [String] {
        let data = try await request("models")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Catalog.self, from: data).data.compactMap { model in
            guard ["llm", "vlm"].contains(model.modelType?.lowercased() ?? "llm") else { return nil }
            return model.id
        }
    }

    func rewrite(_ text: String, mode: DictationMode) async throws -> String {
        let body = Chat(model: mode.modelID, messages: [
            .init(role: "system", content: mode.instruction), .init(role: "user", content: text)
        ], reasoningEffort: mode.effort, chatTemplateKwargs: ["enable_thinking": mode.effort != nil])
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try await request("chat/completions", body: encoder.encode(body))
        return try DictationRewriter.completedText(JSONDecoder().decode(OpenRouterChatResponse.self, from: data))
    }

    private func request(_ path: String, body: Data? = nil) async throws -> Data {
        guard let url = URL(string: "http://127.0.0.1:8000/v1/" + path) else { throw RewriteFailure.localModel }
        var request = URLRequest(url: url, timeoutInterval: body == nil ? 3 : 30)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = try key.read(), !token.isEmpty {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        do {
            try Task.checkCancellation()
            let (data, status) = try await send(request)
            if status == 401 || status == 403 { throw RewriteFailure.missingKey }
            guard status == 200 else { throw RewriteFailure.localModel }
            return data
        } catch let error as URLError {
            throw error.code == .timedOut ? RewriteFailure.timeout : RewriteFailure.localModel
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

    private static func perform(_ request: URLRequest) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForResource = 35
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
