//
//  TranslationResponseLogicExtraTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

// Продолжение `TranslationResponseLogicTests`: основной файл упёрся в `file_length`, а тело
// структуры — в `type_body_length`; расширения того же сьюта живут здесь.

// MARK: - REV-6: устойчивость к вложенным и незакрытым тегам рассуждений

/// Отдельным расширением, а не в теле структуры: та упёрлась в `type_body_length` линтера
/// (тот же приём, что `ShortcutStateMachineTests`).
extension TranslationResponseLogicTests {
    @Test("вложенные одноимённые <think>-блоки вырезаются целиком, а не до первого </think> (REV-6)")
    func stripsNestedSameNameThinkBlocks() {
        let result = TranslationResponseLogic.postProcess(
            content: "<think>a <think>b</think> c</think>Hello", finishReason: "stop", inputLength: 5
        )
        #expect(result == .success("Hello"))
    }

    @Test("незакрытый <think> без пары — весь хвост считается рассуждением, ответ пуст (REV-6)")
    func unclosedThinkTagCutsToEndOfString() {
        let result = TranslationResponseLogic.postProcess(
            content: "<think>only reasoning without a closing tag", finishReason: "stop", inputLength: 5
        )
        #expect(result == .failure(.empty))
    }

    @Test("текст до незакрытого <think> сохраняется, рассуждения после него отрезаются (REV-6)")
    func unclosedThinkTagKeepsTextBeforeIt() {
        let result = TranslationResponseLogic.postProcess(
            content: "Hello <think>and now the model rambles", finishReason: "stop", inputLength: 5
        )
        #expect(result == .success("Hello"))
    }

    @Test("висячий закрывающий </think> без открывающего вырезается как шум (REV-6)")
    func danglingClosingThinkTagIsRemoved() {
        let result = TranslationResponseLogic.postProcess(
            content: "Hello</think> world", finishReason: "stop", inputLength: 5
        )
        #expect(result == .success("Hello world"))
    }

    @Test("<think>…</thinking> — разные имена одной семьи закрывают друг друга, а не режут весь ответ (REV-22)")
    func mismatchedThinkFamilyTagNamesStillClose() {
        let result = TranslationResponseLogic.postProcess(
            content: "<think>рассуждение</thinking>Hello", finishReason: "stop", inputLength: 5
        )
        #expect(result == .success("Hello"))
    }

    @Test("<reasoning>…</think> — тоже одна семья, закрывается независимо от имени (REV-22)")
    func reasoningOpenedAndThinkClosedIsOneFamily() {
        let result = TranslationResponseLogic.postProcess(
            content: "<reasoning>рассуждение</think>Hello", finishReason: "stop", inputLength: 5
        )
        #expect(result == .success("Hello"))
    }
}

// MARK: - REV-21, REV-28: состояние ретраев не зависит от общего счётчика попыток

/// Отдельным расширением, а не в теле структуры — та же причина, что у расширения REV-6:
/// упирались в `type_body_length` линтера.
extension TranslationResponseLogicTests {
    @Test(
        ".refused на второй попытке всё равно даёт короткий промпт, если сетевой ретрай съел счётчик (REV-21)"
    )
    func refusedStillRetriesWithShortPromptAfterUnrelatedNetworkRetry() {
        // Общий счётчик уже вырос на сетевом сбое (attempt: 2), но короткий промпт ещё не
        // пробовали — `hasRetriedShortPrompt` не выводится из `attempt`.
        let decision = TranslationResponseLogic.retryDecision(
            .refused, attempt: 2, retryAfter: nil, hasRetriedShortPrompt: false
        )
        #expect(decision == .retryWithShortPrompt)
    }

    @Test(
        "Код ошибки из тела 200-го ответа классифицируется как статус: 402 → .noCredits (REV-28)"
    )
    func bodyErrorCodeCarriedIntoStatusCodeClassifiesAsNoCredits() {
        // `URLSessionOpenRouterAPI.throwIfFailed` подставляет `bodyError.code` вместо 200 ещё до
        // того, как контекст доходит сюда (REV-28) — `hasBodyError` остаётся true, но
        // классификация обязана пойти по реальному коду, не свернуться в `.server`.
        let context = failureContext(statusCode: 402, hasBodyError: true)
        let failure = TranslationResponseLogic.failure(context, model: "openrouter/free")
        #expect(failure == .noCredits)
    }
}

// MARK: - retryDecision — отдельным расширением: тело структуры упёрлось в `type_body_length`

extension TranslationResponseLogicTests {
    // MARK: - retryDecision (R16, R17)

    @Test(".keyRejected никогда не ретраится, на любой попытке")
    func keyRejectedAlwaysGivesUp() {
        #expect(TranslationResponseLogic.retryDecision(.keyRejected, attempt: 1, retryAfter: nil) == .giveUp)
        #expect(TranslationResponseLogic.retryDecision(.keyRejected, attempt: 2, retryAfter: nil) == .giveUp)
    }

    @Test(".server на второй попытке ещё ретраится (backoff 2 с)")
    func serverRetriesOnAttemptTwo() {
        let decision = TranslationResponseLogic.retryDecision(.server, attempt: 2, retryAfter: nil)
        #expect(decision == .retry(after: 2))
    }

    @Test(".server на третьей попытке сдаётся — максимум две повторные попытки")
    func serverGivesUpOnAttemptThree() {
        let decision = TranslationResponseLogic.retryDecision(.server, attempt: 3, retryAfter: nil)
        #expect(decision == .giveUp)
    }

    @Test(".server на первой попытке ретраится с backoff 1 с, если сервер не назвал Retry-After")
    func serverRetriesOnAttemptOneWithDefaultBackoff() {
        let decision = TranslationResponseLogic.retryDecision(.server, attempt: 1, retryAfter: nil)
        #expect(decision == .retry(after: 1))
    }

    @Test(".rateLimited(retryAfter: 7) ретраится ровно через 7 секунд")
    func rateLimitedRetriesAfterExactHeader() {
        let decision = TranslationResponseLogic.retryDecision(.rateLimited(retryAfter: 7), attempt: 1, retryAfter: 7)
        #expect(decision == .retry(after: 7))
    }

    @Test("Retry-After ровно на потолке (10 с) ещё ретраится (REV-1)")
    func retryAfterAtCeilingStillRetries() {
        let decision = TranslationResponseLogic.retryDecision(.rateLimited(retryAfter: 10), attempt: 1, retryAfter: 10)
        #expect(decision == .retry(after: 10))
    }

    @Test("Retry-After чуть выше потолка (10.5 с) сдаётся, а не ждёт (REV-1)")
    func retryAfterJustOverCeilingGivesUp() {
        let decision = TranslationResponseLogic.retryDecision(
            .rateLimited(retryAfter: 10.5), attempt: 1, retryAfter: 10.5
        )
        #expect(decision == .giveUp)
    }

    @Test("Retry-After неадекватно большой (999999 с) сдаётся, а не вешает сессию (REV-1)")
    func retryAfterHugeGivesUp() {
        let decision = TranslationResponseLogic.retryDecision(
            .rateLimited(retryAfter: 999_999), attempt: 1, retryAfter: 999_999
        )
        #expect(decision == .giveUp)
    }

    @Test(".refused на первой попытке даёт короткий промпт, а не обычный ретрай")
    func refusedRetriesWithShortPromptOnce() {
        let decision = TranslationResponseLogic.retryDecision(.refused, attempt: 1, retryAfter: nil)
        #expect(decision == .retryWithShortPrompt)
    }

    @Test(".refused после уже одного короткого промпта сдаётся — короткий промпт даётся только один раз")
    func refusedGivesUpAfterShortPromptAttempt() {
        let decision = TranslationResponseLogic.retryDecision(
            .refused, attempt: 2, retryAfter: nil, hasRetriedShortPrompt: true
        )
        #expect(decision == .giveUp)
    }

    @Test(
        "400/401/402 и .keychainUnavailable (REV-37) никогда не ретраятся",
        arguments: [
            TranslationFailure.keyRejected,
            TranslationFailure.noCredits,
            TranslationFailure.modelUnavailable("openrouter/free"),
            TranslationFailure.keychainUnavailable
        ]
    )
    func nonRetryableFailuresGiveUp(failure: TranslationFailure) {
        #expect(TranslationResponseLogic.retryDecision(failure, attempt: 1, retryAfter: nil) == .giveUp)
    }
}
