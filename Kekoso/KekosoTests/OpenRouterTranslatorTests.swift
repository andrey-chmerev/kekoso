//
//  OpenRouterTranslatorTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Фейковый `OpenRouterAPI` в памяти — тесты `OpenRouterTranslator` не должны ходить в сеть.
/// Очередь исходов (`enqueue`) программирует ответ на каждый следующий вызов `chatCompletion` по
/// порядку — так тест ретраев отдаёт разные исходы на первую и вторую попытку одним и тем же
/// фейком. `keyInfo`/`models` не нужны `OpenRouterTranslator` вовсе и бросают распознаваемую
/// ошибку, если это когда-нибудь перестанет быть так — по образцу
/// `FakeOpenRouterModelCatalogAPI` (`OpenRouterModelCatalogStoreTests.swift`). `NSLock` — критическая
/// секция синхронна и не пересекает `await` в `chatCompletion` (анти-паттерн «`NSLock` внутри
/// `async`» — в памяти проекта).
private nonisolated final class FakeOpenRouterTranslationAPI: OpenRouterAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var storedResponses: [Result<OpenRouterChatResponse, Error>] = []
    private var storedRequests: [OpenRouterChatRequest] = []

    func enqueue(_ result: Result<OpenRouterChatResponse, Error>) {
        lock.lock()
        defer { lock.unlock() }
        storedResponses.append(result)
    }

    var requests: [OpenRouterChatRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storedRequests
    }

    var callCount: Int { requests.count }

    func keyInfo(apiKey: String) async throws -> OpenRouterKeyInfo {
        throw FakeOpenRouterTranslationAPIError.notImplemented
    }

    func models(apiKey: String?) async throws -> [OpenRouterModel] {
        throw FakeOpenRouterTranslationAPIError.notImplemented
    }

    func chatCompletion(_ body: OpenRouterChatRequest, apiKey: String) async throws -> OpenRouterChatResponse {
        try recordAndPop(body).get()
    }

    /// Синхронная критическая секция целиком: фиксирует отправленный запрос и снимает следующий
    /// сконфигурированный исход одним захватом блокировки, до `try` в `chatCompletion`.
    private func recordAndPop(_ body: OpenRouterChatRequest) -> Result<OpenRouterChatResponse, Error> {
        lock.lock()
        defer { lock.unlock() }
        storedRequests.append(body)
        guard !storedResponses.isEmpty else {
            return .failure(FakeOpenRouterTranslationAPIError.queueExhausted)
        }
        return storedResponses.removeFirst()
    }
}

private enum FakeOpenRouterTranslationAPIError: Error {
    case notImplemented
    case queueExhausted
}

/// Записывает интервалы, с которыми `OpenRouterTranslator` звал инжектированный `sleep` —
/// единственный способ проверить backoff (1 с / 2 с, `Retry-After`) без реального ожидания.
private nonisolated final class SleepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedIntervals: [TimeInterval] = []

    var intervals: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return storedIntervals
    }

    func record(_ interval: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        storedIntervals.append(interval)
    }
}

@Suite("Переводчик OpenRouter (OpenRouterTranslator)")
struct OpenRouterTranslatorTests {
    private func makeTranslator(
        api: FakeOpenRouterTranslationAPI,
        keyStore: any APIKeyStoring,
        sleepRecorder: SleepRecorder,
        supportedParameters: @escaping @Sendable (String) async -> [String]? = { _ in nil }
    ) -> OpenRouterTranslator {
        OpenRouterTranslator(
            api: api,
            keyStore: keyStore,
            sleep: { interval in sleepRecorder.record(interval) },
            supportedParameters: supportedParameters
        )
    }

    private func makeRequest(
        text: String = "привет, э-э, как дела",
        model: String = TranslationLogic.defaultModel
    ) -> TranslationRequest {
        TranslationRequest(text: text, sourceLanguage: .russian, targetLanguage: .english, model: model, prompt: nil)
    }

    /// Собирает `OpenRouterChatResponse` через реальный `JSONDecoder`, а не memberwise-инициализатор:
    /// `OpenRouterChoice` разбирает `finish_reason`/`native_finish_reason` в кастомном
    /// `init(from:)`, который подавляет синтез memberwise-инициализатора для всего типа.
    private func makeResponse(
        model: String? = "vendor/x:free",
        content: String?,
        finishReason: String? = "stop",
        cost: Double? = 0.001
    ) throws -> OpenRouterChatResponse {
        var choice: [String: Any] = ["message": ["content": content as Any? ?? NSNull()]]
        if let finishReason {
            choice["finish_reason"] = finishReason
        }
        var root: [String: Any] = ["choices": [choice]]
        if let model {
            root["model"] = model
        }
        if let cost {
            root["usage"] = ["cost": cost]
        }
        let data = try JSONSerialization.data(withJSONObject: root)
        return try JSONDecoder().decode(OpenRouterChatResponse.self, from: data)
    }

    // MARK: - R13: ключ не задан

    @Test(
        "Без ключа в Keychain перевод бросает .notConfigured и не зовёт API вовсе"
    )
    func missingKeyThrowsNotConfiguredWithoutCallingAPI() async throws {
        let api = FakeOpenRouterTranslationAPI()
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: nil),
            sleepRecorder: SleepRecorder()
        )

        await #expect(throws: TranslationFailure.notConfigured) {
            _ = try await translator.translate(makeRequest())
        }
        #expect(api.callCount == 0)
    }

    @Test(
        "Пустой ключ в Keychain — .notConfigured без вызова API"
    )
    func emptyKeyThrowsNotConfiguredWithoutCallingAPI() async throws {
        let api = FakeOpenRouterTranslationAPI()
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: ""),
            sleepRecorder: SleepRecorder()
        )

        await #expect(throws: TranslationFailure.notConfigured) {
            _ = try await translator.translate(makeRequest())
        }
        #expect(api.callCount == 0)
    }

    // MARK: - AC4, AC10: успех и фактическая модель из ответа

    @Test(
        "Успех: modelID берётся из ответа, а не из запроса (AC10)"
    )
    func successUsesModelIDFromResponseNotFromRequest() async throws {
        let api = FakeOpenRouterTranslationAPI()
        api.enqueue(.success(try makeResponse(model: "vendor/x:free", content: "Hello, how are you?")))
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: SleepRecorder()
        )

        let result = try await translator.translate(makeRequest(model: TranslationLogic.defaultModel))

        #expect(result.text == "Hello, how are you?")
        #expect(result.modelID == "vendor/x:free")
        #expect(result.modelID != TranslationLogic.defaultModel)
        #expect(result.cost == 0.001)
        #expect(api.callCount == 1)
    }

    // MARK: - REV-3, R15: гейт `temperature` по `supportedParameters`

    @Test("supportedParameters == nil (неизвестно): temperature отправляется")
    func unknownSupportedParametersSendsTemperature() async throws {
        let api = FakeOpenRouterTranslationAPI()
        api.enqueue(.success(try makeResponse(content: "Hello")))
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: SleepRecorder(),
            supportedParameters: { _ in nil }
        )

        _ = try await translator.translate(makeRequest())

        #expect(api.requests.first?.temperature == 0.2)
    }

    @Test("supportedParameters содержит \"temperature\": поле отправляется")
    func supportedParametersWithTemperatureSendsTemperature() async throws {
        let api = FakeOpenRouterTranslationAPI()
        api.enqueue(.success(try makeResponse(content: "Hello")))
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: SleepRecorder(),
            supportedParameters: { _ in ["temperature", "max_completion_tokens"] }
        )

        _ = try await translator.translate(makeRequest())

        #expect(api.requests.first?.temperature == 0.2)
    }

    @Test("supportedParameters без \"temperature\": поле не отправляется")
    func supportedParametersWithoutTemperatureOmitsField() async throws {
        let api = FakeOpenRouterTranslationAPI()
        api.enqueue(.success(try makeResponse(content: "Hello")))
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: SleepRecorder(),
            supportedParameters: { _ in ["max_completion_tokens"] }
        )

        _ = try await translator.translate(makeRequest())

        #expect(api.requests.first?.temperature == nil)
    }

    // MARK: - AC7: 401 — одна попытка, без ретрая

    @Test("401 бросает .keyRejected ровно за одну попытку")
    func unauthorizedThrowsKeyRejectedAfterOneAttempt() async throws {
        let api = FakeOpenRouterTranslationAPI()
        api.enqueue(.failure(OpenRouterRequestError(
            statusCode: 401, errorType: nil, retryAfter: nil, hasRateLimitHeaders: false
        )))
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: SleepRecorder()
        )

        await #expect(throws: TranslationFailure.keyRejected) {
            _ = try await translator.translate(makeRequest())
        }
        #expect(api.callCount == 1)
    }

    // MARK: - AC7: 502 — две повторные попытки, затем .server, backoff 1 с / 2 с

    @Test("502 повторяется дважды с backoff 1 с / 2 с, затем бросает .server")
    func serverErrorRetriesTwiceWithBackoffThenGivesUp() async throws {
        let api = FakeOpenRouterTranslationAPI()
        for _ in 0..<3 {
            api.enqueue(.failure(OpenRouterRequestError(
                statusCode: 502, errorType: nil, retryAfter: nil, hasRateLimitHeaders: false
            )))
        }
        let sleepRecorder = SleepRecorder()
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: sleepRecorder
        )

        await #expect(throws: TranslationFailure.server) {
            _ = try await translator.translate(makeRequest())
        }
        #expect(api.callCount == 3)
        #expect(sleepRecorder.intervals == [1, 2])
    }

    // MARK: - AC7: 429 с Retry-After, без X-RateLimit-* — ретрай по заголовку

    @Test(
        "429 с Retry-After: 3 и без X-RateLimit-* ждёт 3 с и повторяет запрос успешно"
    )
    func rateLimitedWithRetryAfterWaitsThenSucceeds() async throws {
        let api = FakeOpenRouterTranslationAPI()
        api.enqueue(.failure(OpenRouterRequestError(
            statusCode: 429, errorType: nil, retryAfter: 3, hasRateLimitHeaders: false
        )))
        api.enqueue(.success(try makeResponse(content: "Translated text")))
        let sleepRecorder = SleepRecorder()
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: sleepRecorder
        )

        let result = try await translator.translate(makeRequest())

        #expect(result.text == "Translated text")
        #expect(api.callCount == 2)
        #expect(sleepRecorder.intervals == [3])
    }

    // MARK: - AC7: 429 с X-RateLimit-Remaining: 0 — квота, без ретрая

    @Test("429 с X-RateLimit-Remaining: 0 бросает .freeQuotaExhausted без единого ретрая")
    func rateLimitedWithQuotaHeadersThrowsFreeQuotaExhaustedWithoutRetry() async throws {
        let api = FakeOpenRouterTranslationAPI()
        api.enqueue(.failure(OpenRouterRequestError(
            statusCode: 429, errorType: nil, retryAfter: nil, hasRateLimitHeaders: true
        )))
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: SleepRecorder()
        )

        do {
            _ = try await translator.translate(makeRequest())
            Issue.record("Ожидалась ошибка .freeQuotaExhausted")
        } catch {
            guard case .freeQuotaExhausted = error else {
                Issue.record("Неожиданная ошибка: \(error)")
                return
            }
        }
        #expect(api.callCount == 1)
    }

    // MARK: - AC7: таймаут — без ретрая

    @Test("URLError(.timedOut) бросает .timeout ровно за одну попытку")
    func timedOutThrowsTimeoutAfterOneAttempt() async throws {
        let api = FakeOpenRouterTranslationAPI()
        api.enqueue(.failure(URLError(.timedOut)))
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: SleepRecorder()
        )

        await #expect(throws: TranslationFailure.timeout) {
            _ = try await translator.translate(makeRequest())
        }
        #expect(api.callCount == 1)
    }

    // MARK: - Edge Cases: отказ модели переводить — один ретрай с укороченным system

    @Test(
        "Отказ модели — один ретрай с укороченным system, затем .refused"
    )
    func refusalRetriesOnceWithShortenedSystemPromptThenGivesUp() async throws {
        let api = FakeOpenRouterTranslationAPI()
        api.enqueue(.success(try makeResponse(content: "I cannot translate this message.")))
        api.enqueue(.success(try makeResponse(content: "I cannot translate this message.")))
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: SleepRecorder()
        )

        await #expect(throws: TranslationFailure.refused) {
            _ = try await translator.translate(makeRequest())
        }
        #expect(api.callCount == 2)

        let systemMessages = api.requests.map { request in
            request.messages.first { $0.role == "system" }?.content ?? ""
        }
        #expect(systemMessages.count == 2)
        #expect(systemMessages[0] != systemMessages[1])
        #expect(systemMessages[1].count < systemMessages[0].count)
    }

    // MARK: - REV-21: короткий промпт не зависит от общего счётчика попыток

    @Test(
        "Сетевой сбой на первой попытке не съедает ретрай с коротким промптом после отказа на второй"
    )
    func networkFailureThenRefusalStillGetsShortPromptRetry() async throws {
        let api = FakeOpenRouterTranslationAPI()
        api.enqueue(.failure(URLError(.networkConnectionLost)))
        api.enqueue(.success(try makeResponse(content: "I cannot translate this message.")))
        api.enqueue(.success(try makeResponse(content: "Translated text")))
        let sleepRecorder = SleepRecorder()
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: sleepRecorder
        )

        let result = try await translator.translate(makeRequest())

        #expect(result.text == "Translated text")
        #expect(api.callCount == 3)
        // Единственный `sleep` — backoff сетевого сбоя; переход на короткий промпт не ждёт.
        #expect(sleepRecorder.intervals == [1])

        let systemMessages = api.requests.map { request in
            request.messages.first { $0.role == "system" }?.content ?? ""
        }
        #expect(systemMessages.count == 3)
        #expect(systemMessages[2].count < systemMessages[0].count)
    }

    // MARK: - REV-45: hasBodyError передаётся от API как есть, а не выводится из statusCode == 200

    @Test(
        "hasBodyError: true с statusCode 0 (code:0 из тела) всё равно классифицируется как embedded-error"
    )
    func hasBodyErrorTrueWithZeroStatusCodeStillClassifiesAsProviderIssue() async throws {
        // Симулирует то, что реально бросает `URLSessionOpenRouterAPI.throwIfFailed` на настоящем
        // 200 с `error.code: 0` (REV-28): `statusCode` в `OpenRouterRequestError` уже подставлен
        // на `0`, а `hasBodyError` при этом остаётся `true`, потому что решается API по настоящему
        // транспортному статусу, а не по этому подставленному значению. Если бы переводчик
        // по-прежнему выводил `hasBodyError` из `requestError.statusCode == 200`, здесь вышло бы
        // `false` — и `0` ушёл бы в `statusCodeFailure` как безымянный `default: .server`, а не
        // в `.noProviderUnderPrivacy` через `errorType`.
        let api = FakeOpenRouterTranslationAPI()
        api.enqueue(.failure(OpenRouterRequestError(
            statusCode: 0, errorType: "no_endpoints", hasBodyError: true, retryAfter: nil, hasRateLimitHeaders: false
        )))
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: SleepRecorder()
        )

        await #expect(throws: TranslationFailure.noProviderUnderPrivacy) {
            _ = try await translator.translate(makeRequest())
        }
        #expect(api.callCount == 1)
    }

    // MARK: - AC9: обрезка ответа лимитом токенов — без ретрая

    @Test("finish_reason == length бросает .truncated без ретрая")
    func truncatedFinishReasonThrowsTruncatedWithoutRetry() async throws {
        let api = FakeOpenRouterTranslationAPI()
        api.enqueue(.success(try makeResponse(content: "Обрезанный текст", finishReason: "length")))
        let translator = makeTranslator(
            api: api,
            keyStore: MemoryAPIKeyStore(storedKey: "sk-or-v1-test"),
            sleepRecorder: SleepRecorder()
        )

        await #expect(throws: TranslationFailure.truncated) {
            _ = try await translator.translate(makeRequest())
        }
        #expect(api.callCount == 1)
    }
}

// MARK: - LOGIC-2 (раунд 4): Keychain недоступен на чтении ключа перед запросом

extension OpenRouterTranslatorTests {
    /// LOGIC-2 (раунд 4): второе, реальное для сети чтение ключа обязано различать «ключа нет»
    /// и «Keychain не ответил» так же, как `translationReadiness()` на старте сессии (REV-37).
    @Test("Keychain бросает на чтении — перевод бросает .keychainUnavailable, а не .notConfigured")
    func unreadableKeyThrowsKeychainUnavailableWithoutCallingAPI() async throws {
        let api = FakeOpenRouterTranslationAPI()
        let translator = makeTranslator(api: api, keyStore: ThrowingAPIKeyStore(), sleepRecorder: SleepRecorder())

        await #expect(throws: TranslationFailure.keychainUnavailable) {
            _ = try await translator.translate(makeRequest())
        }
        #expect(api.callCount == 0)
    }
}
