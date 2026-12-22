import Foundation

nonisolated struct DictationRewriter: DictationRewriting {
    let api: (any OpenRouterAPI)?
    let routerKey: any APIKeyStoring
    let claudeKey: any APIKeyStoring
    let catalog: OpenRouterModelCatalogStore?
    let local: OMLXClient

    func configurationFailure(for provider: RewriteProvider) -> RewriteFailure? {
        if provider.usesCLI && RewriteCLI.executable(provider) == nil { return .missingCLI }
        switch provider {
        case .omlx, .codex: return nil
        case .claude: return claudeKey.readState() == .unreadable ? .unavailable : nil
        case .openRouter: return (try? routerKey.read())?.isEmpty == false ? nil : .missingKey
        }
    }

    func models(for provider: RewriteProvider) async throws -> [String] {
        switch provider {
        case .omlx: return try await local.models()
        case .openRouter:
            let models = await catalog?.load(apiKey: try? routerKey.read()) ?? []
            return Array(Set(["openrouter/free"] + models.map(\.id))).sorted()
        case .claude: return ["haiku", "sonnet", "opus"]
        case .codex: return RewriteCLI.codexModels()
        }
    }

    func rewrite(_ text: String, mode: DictationMode) async throws -> String {
        try Task.checkCancellation()
        guard mode.isReady else { throw RewriteFailure.unavailable }
        let result: String
        switch mode.provider {
        case .omlx:
            result = try await local.rewrite(text, mode: mode)
        case .openRouter:
            result = try await viaRouter(text, mode: mode)
        case .codex:
            result = try await RewriteCLI.run(text, mode: mode)
        case .claude:
            // Не меняем способ оплаты при ошибке чтения сохранённого ключа.
            let key = try claudeKey.read().flatMap { $0.isEmpty ? nil : $0 }
            result = try await RewriteCLI.run(text, mode: mode, key: key)
        }
        let clean = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !clean.localizedCaseInsensitiveContains("<think>"),
              !clean.localizedCaseInsensitiveContains("</think>") else { throw RewriteFailure.invalidResult }
        return clean
    }

    private func viaRouter(_ text: String, mode: DictationMode) async throws -> String {
        guard let api, let key = try routerKey.read(), !key.isEmpty else { throw RewriteFailure.missingKey }
        let body = OpenRouterChatRequest(
            model: mode.modelID,
            messages: [.init(role: "system", content: mode.instruction), .init(role: "user", content: text)],
            temperature: nil,
            maxCompletionTokens: min(16384, max(mode.effort == nil ? 1024 : 8192, text.utf8.count * 2)),
            effort: mode.effort
        )
        let response = try await api.chatCompletion(body, apiKey: key)
        return try Self.completedText(response)
    }

    static func completedText(_ response: OpenRouterChatResponse) throws -> String {
        guard response.error == nil, let choice = response.choices?.first,
              choice.finishReason == "stop", let output = choice.message?.content else {
            throw RewriteFailure.invalidResult
        }
        return output
    }
}
