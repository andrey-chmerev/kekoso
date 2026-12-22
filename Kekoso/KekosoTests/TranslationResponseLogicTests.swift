//
//  TranslationResponseLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Собирает `HTTPFailureContext` с нужными для конкретной строки таблицы полями, остальные —
/// на умолчаниях; вне `struct` и `internal` — им пользуется и продолжение сьюта в
/// `TranslationResponseLogicExtraTests.swift`.
func failureContext(
    statusCode: Int,
    errorType: String? = nil,
    hasBodyError: Bool = false,
    hasRateLimitHeaders: Bool = false,
    retryAfter: TimeInterval? = nil
) -> TranslationResponseLogic.HTTPFailureContext {
    TranslationResponseLogic.HTTPFailureContext(
        statusCode: statusCode,
        errorType: errorType,
        hasBodyError: hasBodyError,
        hasRateLimitHeaders: hasRateLimitHeaders,
        retryAfter: retryAfter
    )
}

/// Тесты `TranslationResponseLogic` (Task 3, R13/R16/R18, AC6/AC7/AC9) — постобработка ответа
/// модели, разбор HTTP-кода в `TranslationFailure`, политика ретраев и план доставки. Всё на
/// голых значениях, без сети: сама причина существования этого типа — проверить эвристики
/// без живого OpenRouter.
@Suite("Логика перевода: ответ, ошибки, ретраи (TranslationResponseLogic)")
struct TranslationResponseLogicTests {
    // MARK: - postProcess: обёртки и ярлыки (AC6)

    @Test("ярлык \"Translation:\" с кавычками снимается целиком (AC6)")
    func stripsLabelAndQuotes() {
        let result = TranslationResponseLogic.postProcess(
            content: "Translation: \"Hello\"", finishReason: "stop", inputLength: 5
        )
        #expect(result == .success("Hello"))
    }

    @Test("блок <think>…</think> вырезается целиком (AC6)")
    func stripsThinkBlock() {
        let result = TranslationResponseLogic.postProcess(
            content: "<think>рассуждение модели</think>Hello", finishReason: "stop", inputLength: 5
        )
        #expect(result == .success("Hello"))
    }

    @Test("тройная обёртка кавычек снимается полностью")
    func stripsThreeQuoteLayers() {
        // Снаружи внутрь: «», '', "" — три прохода снимают все три пары.
        let tripleWrapped = "\"'«Hello»'\""
        let result = TranslationResponseLogic.postProcess(
            content: tripleWrapped, finishReason: "stop", inputLength: 5
        )
        #expect(result == .success("Hello"))
    }

    @Test("четвёртый слой кавычек уже не снимается — предохранитель от бесконечного цикла")
    func keepsFourthQuoteLayer() {
        // Строится изнутри наружу: “Hello” (не снимается) обёрнута в '', затем в "", затем в «» —
        // три прохода снимают три внешних слоя, самый внутренний (типографский) остаётся.
        let innermost = "“Hello”"
        let secondLayer = "'\(innermost)'"
        let thirdLayer = "\"\(secondLayer)\""
        let quadrupleWrapped = "«\(thirdLayer)»"
        let result = TranslationResponseLogic.postProcess(
            content: quadrupleWrapped, finishReason: "stop", inputLength: 5
        )
        #expect(result == .success(innermost))
    }

    @Test("тройной code fence с языком снимается целиком")
    func stripsCodeFence() {
        let fenced = "```text\nHello world\n```"
        let result = TranslationResponseLogic.postProcess(
            content: fenced, finishReason: "stop", inputLength: 10
        )
        #expect(result == .success("Hello world"))
    }

    // MARK: - postProcess: обрезка и пустота (AC9)

    @Test(
        "любое из трёх значений finish_reason считается обрезкой (AC9)",
        arguments: ["length", "max_tokens", "max_output_tokens"]
    )
    func truncatedFinishReasonWins(reason: String) {
        let result = TranslationResponseLogic.postProcess(content: "Hello", finishReason: reason, inputLength: 5)
        #expect(result == .failure(.truncated))
    }

    @Test("content == nil даёт .empty, а не пустую вставку")
    func nilContentIsEmpty() {
        let result = TranslationResponseLogic.postProcess(content: nil, finishReason: "stop", inputLength: 5)
        #expect(result == .failure(.empty))
    }

    @Test("текст, полностью состоящий из обёрток, после очистки тоже .empty")
    func wrappersOnlyBecomesEmpty() {
        let result = TranslationResponseLogic.postProcess(content: "\"\"", finishReason: "stop", inputLength: 5)
        #expect(result == .failure(.empty))
    }

    // MARK: - postProcess: отказ модели

    @Test("явный отказ модели распознаётся по фразе")
    func refusalPhraseDetected() {
        let result = TranslationResponseLogic.postProcess(
            content: "I cannot translate this", finishReason: "stop", inputLength: 5
        )
        #expect(result == .failure(.refused))
    }

    @Test("выход втрое длиннее входа считается болтовнёй модели, а не переводом")
    func oversizedOutputIsRefused() {
        let input = String(repeating: "a", count: 20)
        let output = String(repeating: "b", count: 61)
        let result = TranslationResponseLogic.postProcess(
            content: output, finishReason: "stop", inputLength: input.count
        )
        #expect(result == .failure(.refused))
    }

    @Test("короткий вход не подпадает под предохранитель по длине даже при большом раздутии")
    func shortInputSkipsLengthGuard() {
        let output = String(repeating: "b", count: 61)
        let result = TranslationResponseLogic.postProcess(content: output, finishReason: "stop", inputLength: 10)
        #expect(result == .success(output))
    }

    // MARK: - failure(context:): таблица разбора (R16, AC7, AC8)

    @Test("401 — ключ отвергнут")
    func status401IsKeyRejected() {
        let failure = TranslationResponseLogic.failure(failureContext(statusCode: 401), model: "openrouter/free")
        #expect(failure == .keyRejected)
    }

    @Test("402 — отрицательный баланс, даже на бесплатной модели")
    func status402IsNoCredits() {
        let failure = TranslationResponseLogic.failure(failureContext(statusCode: 402), model: "openrouter/free")
        #expect(failure == .noCredits)
    }

    @Test("429 с заголовками X-RateLimit — дневная квота, сброс на ближайшую полночь UTC")
    func status429WithHeadersIsFreeQuotaExhausted() throws {
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(utcCalendar.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: 15)))
        let expectedReset = try #require(utcCalendar.date(from: DateComponents(year: 2026, month: 9, day: 18)))

        let context = failureContext(statusCode: 429, hasRateLimitHeaders: true)
        let failure = TranslationResponseLogic.failure(context, model: "openrouter/free", now: now)
        #expect(failure == .freeQuotaExhausted(resetsAt: expectedReset))
    }

    @Test("429 с errorType rate_limit_exceeded — тоже дневная квота, даже без заголовков")
    func status429WithErrorTypeIsFreeQuotaExhausted() {
        let context = failureContext(statusCode: 429, errorType: "rate_limit_exceeded")
        let failure = TranslationResponseLogic.failure(context, model: "openrouter/free")
        guard case .freeQuotaExhausted = failure else {
            Issue.record("ожидали .freeQuotaExhausted, получили \(failure)")
            return
        }
    }

    @Test("429 без заголовков и без errorType — провайдер перегружен, а не квота")
    func status429WithoutSignalsIsRateLimited() {
        let context = failureContext(statusCode: 429, retryAfter: 3)
        let failure = TranslationResponseLogic.failure(context, model: "openrouter/free")
        #expect(failure == .rateLimited(retryAfter: 3))
    }

    @Test("400 — модель недоступна")
    func status400IsModelUnavailable() {
        let failure = TranslationResponseLogic.failure(failureContext(statusCode: 400), model: "vendor/removed-model")
        #expect(failure == .modelUnavailable("vendor/removed-model"))
    }

    @Test("404 без признака провайдера — тоже модель недоступна")
    func status404WithoutProviderIsModelUnavailable() {
        let failure = TranslationResponseLogic.failure(failureContext(statusCode: 404), model: "vendor/removed-model")
        #expect(failure == .modelUnavailable("vendor/removed-model"))
    }

    @Test("404 с errorType про провайдера — ограничение приватности сузило выбор")
    func status404WithProviderErrorTypeIsNoProviderUnderPrivacy() {
        let context = failureContext(statusCode: 404, errorType: "no_endpoints")
        let failure = TranslationResponseLogic.failure(context, model: "openrouter/free")
        #expect(failure == .noProviderUnderPrivacy)
    }

    @Test("503 с errorType про провайдера — тоже ограничение приватности")
    func status503WithProviderErrorTypeIsNoProviderUnderPrivacy() {
        let context = failureContext(statusCode: 503, errorType: "no_endpoints")
        let failure = TranslationResponseLogic.failure(context, model: "openrouter/free")
        #expect(failure == .noProviderUnderPrivacy)
    }

    @Test("503 без признака провайдера — обычная серверная ошибка")
    func status503WithoutProviderIsServer() {
        let failure = TranslationResponseLogic.failure(failureContext(statusCode: 503), model: "openrouter/free")
        #expect(failure == .server)
    }

    @Test("502 (5xx общего вида) — серверная ошибка")
    func status5xxIsServer() {
        let failure = TranslationResponseLogic.failure(failureContext(statusCode: 502), model: "openrouter/free")
        #expect(failure == .server)
    }

    @Test("HTTP 200 с error в теле не проходит как успех (AC8)")
    func status200WithBodyErrorIsNotEmpty() {
        let context = failureContext(statusCode: 200, hasBodyError: true)
        let failure = TranslationResponseLogic.failure(context, model: "openrouter/free")
        #expect(failure == .server)
    }

    @Test("HTTP 200 c ошибкой в теле и errorType rate_limit_exceeded классифицируется по errorType (AC8)")
    func status200WithBodyErrorRateLimitIsFreeQuotaExhausted() {
        let context = failureContext(statusCode: 200, errorType: "rate_limit_exceeded", hasBodyError: true)
        let failure = TranslationResponseLogic.failure(context, model: "openrouter/free")
        guard case .freeQuotaExhausted = failure else {
            Issue.record("ожидали .freeQuotaExhausted, получили \(failure)")
            return
        }
    }

    @Test("hasBodyError решает ветку embedded-error сам по себе, даже когда statusCode не 200 (REV-45)")
    func hasBodyErrorAloneRoutesToEmbeddedErrorEvenWithNonMatchingStatusCode() {
        // `statusCode: 0` симулирует подстановку `error.code` из тела (REV-28) — раньше
        // классификация сверяла его с `200` напрямую, что здесь ложно даже когда транспорт
        // реально ответил 200-м; `hasBodyError` один решает ветку embedded-error.
        let context = failureContext(statusCode: 0, errorType: "no_endpoints", hasBodyError: true)
        let failure = TranslationResponseLogic.failure(context, model: "openrouter/free")
        #expect(failure == .noProviderUnderPrivacy)
    }

    @Test("403 — вход отклонён модерацией, свой кейс, не .refused (REV-5)")
    func status403IsInputFlaggedAndNeverRetried() {
        let failure = TranslationResponseLogic.failure(failureContext(statusCode: 403), model: "openrouter/free")
        #expect(failure == .inputFlagged)
        #expect(TranslationResponseLogic.retryDecision(failure, attempt: 1, retryAfter: nil) == .giveUp)
        #expect(TranslationResponseLogic.retryDecision(failure, attempt: 2, retryAfter: nil) == .giveUp)
    }

    // MARK: - failure(urlError:)

    @Test("URLError.timedOut даёт .timeout, а не общий .network")
    func urlErrorTimedOutIsTimeout() {
        let failure = TranslationResponseLogic.failure(urlError: URLError(.timedOut))
        #expect(failure == .timeout)
    }

    @Test("прочие URLError дают .network")
    func otherURLErrorsAreNetwork() {
        let failure = TranslationResponseLogic.failure(urlError: URLError(.notConnectedToInternet))
        #expect(failure == .network)
    }

    // MARK: - failureMessage (R18)

    @Test("сообщение об отрицательном балансе называет именно баланс, а не общую нехватку кредитов")
    func noCreditsMessageMentionsNegativeBalance() {
        let message = TranslationResponseLogic.failureMessage(.noCredits)
        #expect(message.lowercased().contains("negative"))
    }

    @Test("сообщение об исчерпанной квоте упоминает порог 10 $ и сброс по UTC")
    func freeQuotaMessageMentionsThresholdAndUTC() {
        let message = TranslationResponseLogic.failureMessage(.freeQuotaExhausted(resetsAt: nil))
        #expect(message.contains("$10"))
        #expect(message.uppercased().contains("UTC"))
    }

    @Test(
        ".network/.noProviderUnderPrivacy/.timeout называют причину, а не общую фразу (REV-50)",
        arguments: [
            (TranslationFailure.network, "network"),
            (TranslationFailure.noProviderUnderPrivacy, "provider"),
            (TranslationFailure.timeout, "timed out")
        ]
    )
    func transportMessagesNameCauseAndOriginal(failure: TranslationFailure, keyword: String) {
        let message = TranslationResponseLogic.failureMessage(failure).lowercased()
        #expect(message.contains(keyword))
        #expect(message.contains("original"))
    }

    @Test("каждый из 14 кейсов TranslationFailure отдаёт непустой текст")
    func everyFailureCaseHasNonEmptyMessage() {
        let failures: [TranslationFailure] = [
            .notConfigured, .keychainUnavailable, .keyRejected, .noCredits, .freeQuotaExhausted(resetsAt: nil),
            .rateLimited(retryAfter: nil), .modelUnavailable("x"), .noProviderUnderPrivacy,
            .inputFlagged, .refused, .truncated, .empty, .network, .timeout, .server
        ]
        for failure in failures {
            #expect(!TranslationResponseLogic.failureMessage(failure).isEmpty)
        }
    }

    // MARK: - deliveryPlan (R18): продиктованный текст не теряется ни в одной ветке

    @Test("успешный перевод — текст перевода, оригинал сохранён отдельно, notice пуст")
    func deliveryPlanOnSuccess() {
        let result = TranslationResult(text: "Hello", modelID: "vendor/x:free", cost: 0.0001)
        let plan = TranslationResponseLogic.deliveryPlan(
            original: "Привет", targetLanguage: "en", outcome: .success(result)
        )
        #expect(plan.text == "Hello")
        #expect(plan.originalText == "Привет")
        #expect(plan.notice == nil)
        #expect(plan.trace.modelID == "vendor/x:free")
        #expect(plan.trace.failureReason == nil)
    }

    @Test("отказ перевода — вставлен оригинал, notice не пуст, originalText не задваивается (R18)")
    func deliveryPlanOnFailureKeepsOriginalText() {
        let plan = TranslationResponseLogic.deliveryPlan(
            original: "Привет", targetLanguage: "en", outcome: .failure(.server)
        )
        #expect(plan.text == "Привет")
        #expect(plan.originalText == nil)
        #expect(plan.notice != nil)
        #expect(plan.trace.modelID == nil)
        #expect(plan.trace.failureReason != nil)
    }
}
