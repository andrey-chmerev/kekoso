//
//  OpenRouterAPITests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Фейковый транспорт в памяти — тесты `OpenRouterAPI` не должны ходить в сеть. Хранит последний
/// отправленный запрос целиком (по образцу `FakeLicenseHTTPTransport`), чтобы тесты могли
/// проверить и заголовки, и тело JSON, а не только то, что вернул фейк. `OpenRouterHTTPTransport`,
/// в отличие от `LicenseHTTPTransport`, объявлен `Sendable` — фейк обязан быть безопасным по
/// компилятору, а не просто «работает в однопоточном тесте»; критическая секция под `NSLock`
/// синхронна и не пересекает `await` (по образцу `ResultBox`/`SpyProcessor` в
/// `VocabularyPostProcessorTests.swift`, тот же анти-паттерн — `NSLock` внутри `async` — в
/// памяти проекта).
private nonisolated final class FakeOpenRouterHTTPTransport: OpenRouterHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var storedStatusCode = 200
    private var storedBody = Data()
    private var storedHeaderFields: [String: String] = [:]
    private var storedThrownError: Error?
    private var storedCallCount = 0
    private var storedLastRequest: URLRequest?

    var statusCode: Int {
        get { lock.lock(); defer { lock.unlock() }; return storedStatusCode }
        set { lock.lock(); defer { lock.unlock() }; storedStatusCode = newValue }
    }
    var body: Data {
        get { lock.lock(); defer { lock.unlock() }; return storedBody }
        set { lock.lock(); defer { lock.unlock() }; storedBody = newValue }
    }
    var headerFields: [String: String] {
        get { lock.lock(); defer { lock.unlock() }; return storedHeaderFields }
        set { lock.lock(); defer { lock.unlock() }; storedHeaderFields = newValue }
    }
    var thrownError: Error? {
        get { lock.lock(); defer { lock.unlock() }; return storedThrownError }
        set { lock.lock(); defer { lock.unlock() }; storedThrownError = newValue }
    }
    var callCount: Int {
        lock.lock(); defer { lock.unlock() }; return storedCallCount
    }
    var lastRequest: URLRequest? {
        lock.lock(); defer { lock.unlock() }; return storedLastRequest
    }

    func send(_ request: URLRequest) async throws -> (data: Data, response: HTTPURLResponse) {
        let snapshot = recordCall(request)
        if let thrownError = snapshot.thrownError {
            throw thrownError
        }
        guard
            let url = request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: snapshot.statusCode, httpVersion: nil, headerFields: snapshot.headerFields
            )
        else {
            throw FakeOpenRouterTransportError.cannotBuildResponse
        }
        return (snapshot.body, response)
    }

    /// Снимок конфигурации фейка на момент вызова — возвращается синхронной критической секцией
    /// `recordCall`, чтобы `send` читал его уже вне блокировки.
    private struct CallSnapshot {
        let statusCode: Int
        let body: Data
        let headerFields: [String: String]
        let thrownError: Error?
    }

    /// Синхронная критическая секция целиком: фиксирует вызов и снимает конфигурацию фейка одним
    /// захватом блокировки, до первого `await` в `send`, а не по частям вокруг него.
    private func recordCall(_ request: URLRequest) -> CallSnapshot {
        lock.lock()
        defer { lock.unlock() }
        storedCallCount += 1
        storedLastRequest = request
        return CallSnapshot(
            statusCode: storedStatusCode,
            body: storedBody,
            headerFields: storedHeaderFields,
            thrownError: storedThrownError
        )
    }

    /// Разбирает JSON-тело последнего отправленного запроса как объект верхнего уровня — тесты
    /// проверяют, что клиент собрал ровно те поля, что просила задача, ни больше ни меньше.
    var sentJSONBody: [String: Any]? {
        guard let data = lastRequest?.httpBody else {
            return nil
        }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

private enum FakeOpenRouterTransportError: Error {
    case cannotBuildResponse
}

@Suite("Клиент OpenRouter (OpenRouterAPI)")
struct OpenRouterAPITests {
    private func makeAPI(transport: FakeOpenRouterHTTPTransport) -> URLSessionOpenRouterAPI {
        URLSessionOpenRouterAPI(serviceTransport: transport, translationTransport: transport)
    }

    private func makeRequestBody() -> OpenRouterChatRequest {
        OpenRouterChatRequest(
            model: "openrouter/free",
            messages: [OpenRouterChatMessage(role: "user", content: "привет")],
            temperature: 0.2,
            maxCompletionTokens: 512
        )
    }

    // MARK: - chatCompletion: форма запроса (R15, R22)

    @Test("Запрос перевода несёт три заголовка атрибуции и ключ")
    func chatCompletionSendsAttributionHeaders() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.body = Data(#"{"id":"gen-1","choices":[]}"#.utf8)
        let api = makeAPI(transport: transport)

        _ = try await api.chatCompletion(makeRequestBody(), apiKey: "sk-or-v1-test")

        let headers = transport.lastRequest?.allHTTPHeaderFields
        #expect(headers?["HTTP-Referer"] == "https://kekoso.app")
        #expect(headers?["X-OpenRouter-Title"] == "Kekoso")
        #expect(headers?["Authorization"] == "Bearer sk-or-v1-test")
        #expect(headers?["Content-Type"] == "application/json")
    }

    @Test("Тело запроса несёт model/messages/max_completion_tokens/reasoning/provider/stream и ничего лишнего")
    func chatCompletionBodyCarriesExactFields() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.body = Data(#"{"id":"gen-1","choices":[]}"#.utf8)
        let api = makeAPI(transport: transport)

        _ = try await api.chatCompletion(makeRequestBody(), apiKey: "sk-or-v1-test")

        let sent = try #require(transport.sentJSONBody)
        #expect(sent["model"] as? String == "openrouter/free")
        #expect((sent["messages"] as? [[String: Any]])?.count == 1)
        #expect(sent["max_completion_tokens"] as? Int == 512)
        let reasoning = try #require(sent["reasoning"] as? [String: Any])
        #expect(reasoning["enabled"] as? Bool == false)
        #expect(reasoning["exclude"] as? Bool == true)
        let provider = try #require(sent["provider"] as? [String: Any])
        #expect(provider["data_collection"] as? String == "deny")
        #expect(sent["stream"] as? Bool == false)
        // Запреты (задача, Task 4): эти поля структурно не существуют у OpenRouterChatRequest —
        // отправить их клиент не может, а не просто "не заполняет" (Pitfall 2, 12, 14, 17).
        #expect(sent["max_tokens"] == nil)
        #expect(sent["stop"] == nil)
        #expect(sent["response_format"] == nil)
        #expect(sent["models"] == nil)
    }

    // MARK: - AC8, REV-28: 200 с error в теле — отказ, не успех, код тела переносится в statusCode

    @Test("chatCompletion: 200 с error.code 429 в теле переносит его в statusCode (Pitfall 1)")
    func chatCompletionBodyErrorAt200CarriesRateLimitCode() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.statusCode = 200
        transport.body = Data("""
        {"id":"gen-1","error":{"code":429,"message":"Rate limit exceeded",\
        "metadata":{"error_type":"rate_limit_exceeded"}}}
        """.utf8)
        let api = makeAPI(transport: transport)

        await #expect(
            throws: OpenRouterRequestError(
                statusCode: 429,
                errorType: "rate_limit_exceeded",
                hasBodyError: true,
                retryAfter: nil,
                hasRateLimitHeaders: false
            )
        ) {
            _ = try await api.chatCompletion(makeRequestBody(), apiKey: "sk-or-v1-test")
        }
    }

    @Test("chatCompletion: 200 с error.code 402 без errorType переносит его в statusCode (REV-28)")
    func chatCompletionBodyErrorAt200CarriesNoCreditsCode() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.statusCode = 200
        transport.body = Data(#"{"id":"gen-1","error":{"code":402,"message":"Insufficient credits"}}"#.utf8)
        let api = makeAPI(transport: transport)

        await #expect(
            throws: OpenRouterRequestError(
                statusCode: 402,
                errorType: nil,
                hasBodyError: true,
                retryAfter: nil,
                hasRateLimitHeaders: false
            )
        ) {
            _ = try await api.chatCompletion(makeRequestBody(), apiKey: "sk-or-v1-test")
        }
    }

    @Test("chatCompletion: 200 с error без code остаётся statusCode 200 — прежняя ветка (REV-28)")
    func chatCompletionBodyErrorAt200WithoutCodeStaysAt200() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.statusCode = 200
        transport.body = Data(#"{"id":"gen-1","error":{"message":"Something went wrong"}}"#.utf8)
        let api = makeAPI(transport: transport)

        await #expect(
            throws: OpenRouterRequestError(
                statusCode: 200,
                errorType: nil,
                hasBodyError: true,
                retryAfter: nil,
                hasRateLimitHeaders: false
            )
        ) {
            _ = try await api.chatCompletion(makeRequestBody(), apiKey: "sk-or-v1-test")
        }
    }

    @Test("chatCompletion: 200 с error.code 0 и errorType no_endpoints — hasBodyError остаётся true (REV-45)")
    func chatCompletionBodyErrorAt200WithZeroCodeKeepsHasBodyError() async throws {
        // `code: 0` — легитимное значение из тела (не «отсутствует»), и после подстановки в
        // `statusCode` (REV-28) неотличимо на глаз от «настоящего HTTP 0». `hasBodyError`
        // обязан остаться `true`, потому что он решается по настоящему транспортному статусу
        // (200) до этой подстановки, а не по итоговому `statusCode`.
        let transport = FakeOpenRouterHTTPTransport()
        transport.statusCode = 200
        transport.body = Data("""
        {"id":"gen-1","error":{"code":0,"metadata":{"error_type":"no_endpoints"}}}
        """.utf8)
        let api = makeAPI(transport: transport)

        await #expect(
            throws: OpenRouterRequestError(
                statusCode: 0,
                errorType: "no_endpoints",
                hasBodyError: true,
                retryAfter: nil,
                hasRateLimitHeaders: false
            )
        ) {
            _ = try await api.chatCompletion(makeRequestBody(), apiKey: "sk-or-v1-test")
        }
    }

    // MARK: - HTTP-статус ошибки: 401/402/429, Retry-After, X-RateLimit-Remaining

    @Test("chatCompletion: 401 бросает ошибку с тем же статусом и типом")
    func chatCompletionUnauthorizedThrows() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.statusCode = 401
        transport.body = Data(#"{"error":{"code":401,"message":"Invalid API key"}}"#.utf8)
        let api = makeAPI(transport: transport)

        await #expect(
            throws: OpenRouterRequestError(
                statusCode: 401,
                errorType: nil,
                hasBodyError: false,
                retryAfter: nil,
                hasRateLimitHeaders: false
            )
        ) {
            _ = try await api.chatCompletion(makeRequestBody(), apiKey: "bad-key")
        }
    }

    @Test("chatCompletion: 402 бросает ошибку с тем же статусом")
    func chatCompletionPaymentRequiredThrows() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.statusCode = 402
        transport.body = Data(#"{"error":{"code":402,"message":"Insufficient credits"}}"#.utf8)
        let api = makeAPI(transport: transport)

        await #expect(
            throws: OpenRouterRequestError(
                statusCode: 402,
                errorType: nil,
                hasBodyError: false,
                retryAfter: nil,
                hasRateLimitHeaders: false
            )
        ) {
            _ = try await api.chatCompletion(makeRequestBody(), apiKey: "sk-or-v1-test")
        }
    }

    @Test("chatCompletion: 429 с Retry-After: 7 несёт retryAfter == 7 и hasRateLimitHeaders")
    func chatCompletionRateLimitedCarriesRetryAfterAndHeaderFlag() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.statusCode = 429
        transport.headerFields = ["Retry-After": "7", "X-RateLimit-Remaining": "0"]
        transport.body = Data("""
        {"error":{"code":429,"message":"Rate limit exceeded","metadata":{"error_type":"rate_limit_exceeded"}}}
        """.utf8)
        let api = makeAPI(transport: transport)

        do {
            _ = try await api.chatCompletion(makeRequestBody(), apiKey: "sk-or-v1-test")
            Issue.record("Ожидался OpenRouterRequestError")
        } catch let error as OpenRouterRequestError {
            #expect(error.statusCode == 429)
            #expect(error.errorType == "rate_limit_exceeded")
            #expect(error.hasBodyError == false)
            #expect(error.retryAfter == 7)
            #expect(error.hasRateLimitHeaders)
        }
    }

    @Test("URLError транспорта пробрасывается как есть, не оборачивается")
    func transportFailurePropagatesAsURLError() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.thrownError = URLError(.notConnectedToInternet)
        let api = makeAPI(transport: transport)

        await #expect(throws: URLError.self) {
            _ = try await api.chatCompletion(makeRequestBody(), apiKey: "sk-or-v1-test")
        }
    }

    // MARK: - keyInfo (R2, R3)

    @Test("keyInfo разбирает free_model_daily_requests и is_free_tier из конверта data")
    func keyInfoDecodesFreeModelDailyRequests() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.body = Data("""
        {"data":{"is_free_tier":true,"limit":10,"usage":0.5,\
        "free_model_daily_requests":{"limit":50,"remaining":38,"used":12}}}
        """.utf8)
        let api = makeAPI(transport: transport)

        let info = try await api.keyInfo(apiKey: "sk-or-v1-test")

        #expect(info.isFreeTier == true)
        #expect(info.limit == 10)
        #expect(info.usage == 0.5)
        #expect(info.freeModelDailyRequests?.limit == 50)
        #expect(info.freeModelDailyRequests?.remaining == 38)
        #expect(transport.lastRequest?.url?.path == "/api/v1/key")
        #expect(transport.lastRequest?.httpMethod == "GET")
        #expect(transport.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-v1-test")
    }

    // MARK: - models (R6)

    @Test("models с неизвестными полями и без pricing декодируется")
    func modelsDecodeWithUnknownFieldsAndMissingPricing() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.body = Data("""
        {"data":[{"id":"openrouter/free","name":"Free","canonical_slug":"openrouter/free",\
        "context_length":128000,"architecture":{"modality":"text->text"}},\
        {"id":"deepseek/deepseek-flash","name":"DeepSeek Flash",\
        "pricing":{"prompt":"0.0000006","completion":"0.0000012"},\
        "supported_parameters":["temperature","max_completion_tokens"]}]}
        """.utf8)
        let api = makeAPI(transport: transport)

        let models = try await api.models(apiKey: "sk-or-v1-test")

        #expect(models.count == 2)
        #expect(models[0].id == "openrouter/free")
        #expect(models[0].pricing == nil)
        #expect(models[1].pricing?.prompt == "0.0000006")
        #expect(models[1].supportedParameters == ["temperature", "max_completion_tokens"])
    }

    @Test("models(apiKey: nil) бьёт в /models, с ключом — в /models/user")
    func modelsPathDependsOnAPIKeyPresence() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.body = Data(#"{"data":[]}"#.utf8)
        let api = makeAPI(transport: transport)

        _ = try await api.models(apiKey: nil)
        #expect(transport.lastRequest?.url?.path == "/api/v1/models")
        #expect(transport.lastRequest?.value(forHTTPHeaderField: "Authorization") == nil)

        _ = try await api.models(apiKey: "sk-or-v1-test")
        #expect(transport.lastRequest?.url?.path == "/api/v1/models/user")
        #expect(transport.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-v1-test")
    }

    // MARK: - chatCompletion: ответ без choices (Pitfall 1)

    @Test("Ответ без choices декодируется, choices == nil, а не сбой разбора")
    func chatCompletionResponseWithoutChoicesDecodes() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.body = Data(#"{"id":"gen-1","model":"openrouter/free"}"#.utf8)
        let api = makeAPI(transport: transport)

        let response = try await api.chatCompletion(makeRequestBody(), apiKey: "sk-or-v1-test")

        #expect(response.id == "gen-1")
        #expect(response.model == "openrouter/free")
        #expect(response.choices == nil)
        #expect(response.error == nil)
    }

    @Test("Ответ с choices разбирает content и finish_reason из native_finish_reason как запасной")
    func chatCompletionResponseFallsBackToNativeFinishReason() async throws {
        let transport = FakeOpenRouterHTTPTransport()
        transport.body = Data("""
        {"id":"gen-1","model":"openrouter/free","choices":[{"message":{"content":"hello"},\
        "native_finish_reason":"stop"}],"usage":{"cost":0.0002}}
        """.utf8)
        let api = makeAPI(transport: transport)

        let response = try await api.chatCompletion(makeRequestBody(), apiKey: "sk-or-v1-test")

        #expect(response.choices?.first?.message?.content == "hello")
        #expect(response.choices?.first?.finishReason == "stop")
        #expect(response.usage?.cost == 0.0002)
    }

    // MARK: - Профили таймаута транспорта (R17, REV-32)

    @Test(
        "Profile.requestTimeout/resourceTimeout закреплены за каждым профилем (R17)",
        arguments: [
            (URLSessionOpenRouterHTTPTransport.Profile.service, TimeInterval(10), TimeInterval(15)),
            (URLSessionOpenRouterHTTPTransport.Profile.translation, TimeInterval(20), TimeInterval(25))
        ]
    )
    func profileTimeoutsMatchSpec(
        profile: URLSessionOpenRouterHTTPTransport.Profile,
        request: TimeInterval,
        resource: TimeInterval
    ) {
        #expect(profile.requestTimeout == request)
        #expect(profile.resourceTimeout == resource)
    }
}
