//
//  IntegrationsViewLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Фейк `OpenRouterAPI` в памяти — тесты `IntegrationsViewLogic.verify` не должны ходить в сеть.
/// Реализует протокол целиком (три ручки), хотя `verify` вызывает только `keyInfo(apiKey:)` —
/// `models`/`chatCompletion` заведомо не вызываются и бросают распознаваемую ошибку, если это
/// когда-нибудь перестанет быть так (тот же приём, что `FakeOpenRouterModelCatalogAPI`).
/// `NSLock` — по образцу `FakeOpenRouterHTTPTransport`: критическая секция синхронна и не
/// пересекает `await` в `keyInfo`.
private nonisolated final class FakeIntegrationsAPI: OpenRouterAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var storedKeyInfoResult: Result<OpenRouterKeyInfo, Error> = .failure(FakeIntegrationsAPIError.notConfigured)
    private var storedLastAPIKey: String?
    private var storedCallCount = 0

    var keyInfoResult: Result<OpenRouterKeyInfo, Error> {
        get { lock.lock(); defer { lock.unlock() }; return storedKeyInfoResult }
        set { lock.lock(); defer { lock.unlock() }; storedKeyInfoResult = newValue }
    }

    var lastAPIKey: String? {
        lock.lock(); defer { lock.unlock() }; return storedLastAPIKey
    }

    var callCount: Int {
        lock.lock(); defer { lock.unlock() }; return storedCallCount
    }

    func keyInfo(apiKey: String) async throws -> OpenRouterKeyInfo {
        try recordCall(apiKey: apiKey).get()
    }

    func models(apiKey: String?) async throws -> [OpenRouterModel] {
        throw FakeIntegrationsAPIError.notImplemented
    }

    func chatCompletion(_ body: OpenRouterChatRequest, apiKey: String) async throws -> OpenRouterChatResponse {
        throw FakeIntegrationsAPIError.notImplemented
    }

    /// Синхронная критическая секция целиком: фиксирует вызов и снимает сконфигурированный
    /// исход одним захватом блокировки, до `try` в `keyInfo`, а не по частям вокруг него.
    private func recordCall(apiKey: String) -> Result<OpenRouterKeyInfo, Error> {
        lock.lock()
        defer { lock.unlock() }
        storedCallCount += 1
        storedLastAPIKey = apiKey
        return storedKeyInfoResult
    }
}

private nonisolated enum FakeIntegrationsAPIError: Error {
    case notImplemented
    case notConfigured
}

/// Фейк `APIKeyStoring`, у которого можно включить отказ на чтении и/или на записи (REV-8) —
/// `MemoryAPIKeyStore` такого не умеет, а тесты `commit`/`initialStatus` должны различать
/// «Keychain недоступен» от «ключа там нет». `NSLock` по тому же образцу, что `FakeIntegrationsAPI`.
private nonisolated final class FailingAPIKeyStore: APIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storedKey: String?
    private let failRead: Bool
    private let failWrite: Bool

    init(storedKey: String? = nil, failRead: Bool = false, failWrite: Bool = false) {
        self.storedKey = storedKey
        self.failRead = failRead
        self.failWrite = failWrite
    }

    func read() throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        if failRead { throw FailingAPIKeyStoreError.read }
        return storedKey
    }

    func write(_ key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if failWrite { throw FailingAPIKeyStoreError.write }
        storedKey = key
    }

    func delete() throws {
        lock.lock()
        defer { lock.unlock() }
        storedKey = nil
    }
}

private nonisolated enum FailingAPIKeyStoreError: Error {
    case read
    case write
}

@Suite("Раздел Integrations: ключ OpenRouter (IntegrationsViewLogic)")
struct IntegrationsViewLogicTests {
    /// `OpenRouterKeyInfo` не даёт memberwise-инициализатор (собственный `init(from decoder:)`
    /// заменяет его, см. `OpenRouterModels.swift`) — тесты собирают значение тем же способом,
    /// что и сам тип на проводе: разбором JSON конверта `{"data": {...}}`.
    private func makeKeyInfo(remaining: Int?, limit: Int?, isFreeTier: Bool?) throws -> OpenRouterKeyInfo {
        let remainingJSON = remaining.map(String.init) ?? "null"
        let limitJSON = limit.map(String.init) ?? "null"
        let isFreeTierJSON = isFreeTier.map(String.init) ?? "null"
        let json = """
        {"data":{"is_free_tier":\(isFreeTierJSON),"limit":50,"usage":0,\
        "free_model_daily_requests":{"remaining":\(remainingJSON),"limit":\(limitJSON)}}}
        """
        return try JSONDecoder().decode(OpenRouterKeyInfo.self, from: Data(json.utf8))
    }

    // MARK: - verify (AC2, AC3) — только сеть, без записи (REV-2)

    @Test("Отвергнутый ключ (401): .rejected")
    func rejectedKeyIsRejected() async throws {
        let api = FakeIntegrationsAPI()
        api.keyInfoResult = .failure(OpenRouterRequestError(
            statusCode: 401, errorType: "invalid_credentials",
            retryAfter: nil, hasRateLimitHeaders: false
        ))

        let outcome = await IntegrationsViewLogic.verify(rawKey: "sk-or-v1-bad", api: api)

        #expect(outcome == .rejected)
    }

    @Test("Отвергнутый ключ (403): .rejected")
    func forbiddenKeyIsRejected() async throws {
        let api = FakeIntegrationsAPI()
        api.keyInfoResult = .failure(OpenRouterRequestError(
            statusCode: 403, errorType: nil, retryAfter: nil, hasRateLimitHeaders: false
        ))

        let outcome = await IntegrationsViewLogic.verify(rawKey: "sk-or-v1-bad", api: api)

        #expect(outcome == .rejected)
    }

    @Test("Верный ключ: .accepted с квотой из ответа")
    func validKeyIsAcceptedWithQuota() async throws {
        let api = FakeIntegrationsAPI()
        api.keyInfoResult = .success(try makeKeyInfo(remaining: 42, limit: 50, isFreeTier: true))

        let outcome = await IntegrationsViewLogic.verify(rawKey: "sk-or-v1-good", api: api)

        #expect(outcome == .accepted(IntegrationsViewLogic.KeyQuota(remaining: 42, limit: 50, isFreeTier: true)))
    }

    @Test("Сеть недоступна: .offline")
    func networkFailureIsOffline() async throws {
        let api = FakeIntegrationsAPI()
        api.keyInfoResult = .failure(URLError(.notConnectedToInternet))

        let outcome = await IntegrationsViewLogic.verify(rawKey: "sk-or-v1-new", api: api)

        #expect(outcome == .offline)
    }

    @Test("Пробелы вокруг ключа обрезаются перед проверкой")
    func verifyTrimsWhitespace() async throws {
        let api = FakeIntegrationsAPI()
        api.keyInfoResult = .success(try makeKeyInfo(remaining: 1, limit: 1, isFreeTier: false))

        _ = await IntegrationsViewLogic.verify(rawKey: "  sk-or-v1-good \n", api: api)

        #expect(api.lastAPIKey == "sk-or-v1-good")
    }

    // MARK: - commit (REV-2, REV-8, REV-38) — единственное место, которое пишет в Keychain

    @Test("commit: .accepted записывает нормализованный ключ, исход проходит насквозь")
    func commitAcceptedWritesKey() throws {
        let store = MemoryAPIKeyStore()
        let quota = IntegrationsViewLogic.KeyQuota(remaining: 42, limit: 50, isFreeTier: true)

        let outcome = IntegrationsViewLogic.commit(
            outcome: .accepted(quota), rawKey: "  sk-or-v1-good \n", store: store
        )

        #expect(outcome == .accepted(quota))
        #expect(try store.read() == "sk-or-v1-good")
    }

    @Test("commit: .rejected не трогает хранилище и проходит насквозь")
    func commitRejectedLeavesStoreUntouched() throws {
        let store = MemoryAPIKeyStore(storedKey: "sk-or-v1-previous")

        let outcome = IntegrationsViewLogic.commit(outcome: .rejected, rawKey: "sk-or-v1-bad", store: store)

        #expect(outcome == .rejected)
        #expect(try store.read() == "sk-or-v1-previous")
    }

    @Test("commit: .offline не трогает хранилище и проходит насквозь")
    func commitOfflineLeavesStoreUntouched() throws {
        let store = MemoryAPIKeyStore(storedKey: "sk-or-v1-previous")

        let outcome = IntegrationsViewLogic.commit(outcome: .offline, rawKey: "sk-or-v1-new", store: store)

        #expect(outcome == .offline)
        #expect(try store.read() == "sk-or-v1-previous")
    }

    @Test("commit: сеть подтвердила ключ, но запись в Keychain падает — .storeWriteFailed")
    func commitWriteFailureReturnsStoreWriteFailed() async throws {
        let api = FakeIntegrationsAPI()
        api.keyInfoResult = .success(try makeKeyInfo(remaining: 1, limit: 1, isFreeTier: false))
        let store = FailingAPIKeyStore(failWrite: true)

        let outcome = await IntegrationsViewLogic.verify(rawKey: "sk-or-v1-good", api: api)
        let finalOutcome = IntegrationsViewLogic.commit(outcome: outcome, rawKey: "sk-or-v1-good", store: store)

        #expect(api.callCount == 1)
        #expect(finalOutcome == .storeWriteFailed)
    }

    // MARK: - apply (REV-38) — единственная связь между исходом попытки и статусом хранилища

    @Test("apply: .accepted двигает статус к .verified с квотой")
    func applyAcceptedMovesToVerified() {
        let quota = IntegrationsViewLogic.KeyQuota(remaining: 1, limit: 1, isFreeTier: false)

        let status = IntegrationsViewLogic.apply(outcome: .accepted(quota), to: .notSet)

        #expect(status == .verified(quota))
    }

    @Test("apply: verified → отвергнутый черновик → статус остаётся .verified (REV-38)")
    func applyRejectedLeavesVerifiedUntouched() {
        let quota = IntegrationsViewLogic.KeyQuota(remaining: 5, limit: 5, isFreeTier: false)
        let stored = IntegrationsViewLogic.StoredKeyStatus.verified(quota)

        let status = IntegrationsViewLogic.apply(outcome: .rejected, to: stored)

        #expect(status == stored)
    }

    @Test("apply: verified → сеть недоступна → статус остаётся .verified")
    func applyOfflineLeavesVerifiedUntouched() {
        let quota = IntegrationsViewLogic.KeyQuota(remaining: 5, limit: 5, isFreeTier: false)
        let stored = IntegrationsViewLogic.StoredKeyStatus.verified(quota)

        let status = IntegrationsViewLogic.apply(outcome: .offline, to: stored)

        #expect(status == stored)
    }

    @Test("apply: verified → запись нового ключа падает → статус остаётся прежним .verified")
    func applyStoreWriteFailedLeavesStatusUntouched() {
        let quota = IntegrationsViewLogic.KeyQuota(remaining: 5, limit: 5, isFreeTier: false)
        let stored = IntegrationsViewLogic.StoredKeyStatus.verified(quota)

        let status = IntegrationsViewLogic.apply(outcome: .storeWriteFailed, to: stored)

        #expect(status == stored)
    }

    // MARK: - shouldApply (REV-2)

    @Test("shouldApply: поколение не менялось — true, результат применяется")
    func shouldApplySameGeneration() {
        #expect(IntegrationsViewLogic.shouldApply(startedGeneration: 2, currentGeneration: 2))
    }

    @Test("shouldApply: поколение сменилось за время сети — false, результат отбрасывается")
    func shouldApplyChangedGeneration() {
        #expect(!IntegrationsViewLogic.shouldApply(startedGeneration: 2, currentGeneration: 3))
    }

    // MARK: - normalizeKey / initialStatus

    @Test("normalizeKey обрезает пробелы и переносы строк по краям")
    func normalizeKeyTrims() {
        #expect(IntegrationsViewLogic.normalizeKey("  sk-or-v1-abc\n") == "sk-or-v1-abc")
    }

    @Test("initialStatus: пустое хранилище — .notSet")
    func initialStatusEmptyStore() {
        let store = MemoryAPIKeyStore()
        #expect(IntegrationsViewLogic.initialStatus(store: store) == .notSet)
    }

    @Test("initialStatus: ключ есть с прошлого раза — .verified(nil), квота не угадывается")
    func initialStatusStoredKey() {
        let store = MemoryAPIKeyStore(storedKey: "sk-or-v1-abc")
        #expect(IntegrationsViewLogic.initialStatus(store: store) == .verified(nil))
    }

    @Test("initialStatus: Keychain не читается — .unreadable, не .notSet")
    func initialStatusReadFailure() {
        // Общий `ThrowingAPIKeyStore`, а не `FailingAPIKeyStore(failRead:)` (REV-64): для «чтение
        // всегда падает» в тестовой цели один фейк; `FailingAPIKeyStore` остаётся ради `failWrite`.
        #expect(IntegrationsViewLogic.initialStatus(store: ThrowingAPIKeyStore()) == .unreadable)
    }

    // MARK: - initialStatus(store:keyRejected:) (REV-23)

    @Test("initialStatus: ключ есть, но был отвергнут во время диктовки — .rejectedDuringDictation, не .verified")
    func initialStatusHonorsKeyRejectedFlag() {
        let store = MemoryAPIKeyStore(storedKey: "sk-or-v1-abc")
        let status = IntegrationsViewLogic.initialStatus(store: store, keyRejected: { true })
        #expect(status == .rejectedDuringDictation)
    }

    @Test("initialStatus: флаг отказа опущен — прежнее поведение, .verified(nil)")
    func initialStatusDefaultKeyRejectedIsFalse() {
        let store = MemoryAPIKeyStore(storedKey: "sk-or-v1-abc")
        #expect(IntegrationsViewLogic.initialStatus(store: store) == .verified(nil))
    }

    @Test("initialStatus: ключа нет — флаг отказа не влияет, всё ещё .notSet")
    func initialStatusEmptyStoreIgnoresRejectedFlag() {
        let store = MemoryAPIKeyStore()
        #expect(IntegrationsViewLogic.initialStatus(store: store, keyRejected: { true }) == .notSet)
    }

    // MARK: - shouldClearInput (REV-26)

    @Test("shouldClearInput: поле не менялось — true, можно очищать")
    func shouldClearInputUnchangedField() {
        #expect(IntegrationsViewLogic.shouldClearInput(keyInput: "sk-or-v1-good", verifiedRawKey: "sk-or-v1-good"))
    }

    @Test("shouldClearInput: человек уже печатает новый ключ — false, поле не трогаем")
    func shouldClearInputChangedField() {
        #expect(!IntegrationsViewLogic.shouldClearInput(keyInput: "sk-or-v1-new", verifiedRawKey: "sk-or-v1-good"))
    }

    // MARK: - quotaText (R3)

    @Test("quotaText на free tier называет остаток и подсказку про $10")
    func quotaTextFreeTierMentionsCreditsHint() {
        let text = IntegrationsViewLogic.quotaText(
            IntegrationsViewLogic.KeyQuota(remaining: 42, limit: 50, isFreeTier: true)
        )

        #expect(text.contains("42"))
        #expect(text.contains("50"))
        #expect(text.contains("$10"))
    }

    @Test("quotaText вне free tier не показывает подсказку про кредиты")
    func quotaTextPaidTierSkipsCreditsHint() {
        let text = IntegrationsViewLogic.quotaText(
            IntegrationsViewLogic.KeyQuota(remaining: 5, limit: 5, isFreeTier: false)
        )

        #expect(!text.contains("$10"))
    }

    // MARK: - attemptBannerText / unreadableStoredKeyText (REV-8, REV-38)

    @Test("attemptBannerText: .accepted не показывает баннер — статус уже несёт .verified")
    func attemptBannerTextAcceptedIsNil() {
        let quota = IntegrationsViewLogic.KeyQuota(remaining: 1, limit: 1, isFreeTier: false)
        #expect(IntegrationsViewLogic.attemptBannerText(.accepted(quota)) == nil)
    }

    @Test("attemptBannerText: .storeWriteFailed называет Keychain, а не сеть")
    func attemptBannerTextStoreWriteFailedMentionsKeychain() throws {
        let text = try #require(IntegrationsViewLogic.attemptBannerText(.storeWriteFailed))
        #expect(text.contains("Keychain"))
    }

    @Test("attemptBannerText: .rejected и .offline дают разный текст")
    func attemptBannerTextRejectedDiffersFromOffline() throws {
        let rejected = try #require(IntegrationsViewLogic.attemptBannerText(.rejected))
        let offline = try #require(IntegrationsViewLogic.attemptBannerText(.offline))
        #expect(rejected != offline)
    }

    @Test("removeFailedText говорит про удаление и повтор, а не про чтение ключа (CONV-4)")
    func removeFailedTextNamesRemovalAndRetry() {
        #expect(IntegrationsViewLogic.removeFailedText.contains("remove"))
        #expect(IntegrationsViewLogic.removeFailedText.contains("Try again"))
        #expect(IntegrationsViewLogic.removeFailedText != IntegrationsViewLogic.unreadableStoredKeyText)
    }

    @Test("unreadableStoredKeyText отличается от текста отклонённого ключа")
    func unreadableStoredKeyTextDiffersFromRejected() {
        #expect(IntegrationsViewLogic.unreadableStoredKeyText != IntegrationsViewLogic.rejectedDuringDictationText)
    }

    // MARK: - dataDisclosureText (R4)

    @Test("dataDisclosureText называет OpenRouter и что аудио не покидает Мак")
    func dataDisclosureTextNamesOpenRouterAndAudio() {
        let text = IntegrationsViewLogic.dataDisclosureText

        #expect(text.contains("OpenRouter"))
        #expect(text.contains("Audio never leaves"))
        // REV-59: «Verify» и список моделей — сетевые вызовы к openrouter.ai, названы явно.
        #expect(text.contains("Verify"))
        #expect(text.contains("model list"))
    }
}
