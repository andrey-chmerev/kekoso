//
//  KeyRejectionObservingTranslatorTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты декоратора `KeyRejectionObservingTranslator` (REV-23) — `MockTranslator` из
/// `MockTranslator.swift` играет роль обёрнутого `TextTranslating`, никакая сеть не участвует.
@Suite("Наблюдатель за отказом ключа (KeyRejectionObservingTranslator)")
struct KeyRejectionObservingTranslatorTests {
    private func makeRequest() -> TranslationRequest {
        TranslationRequest(
            text: "hello",
            sourceLanguage: nil,
            targetLanguage: .init(code: "de"),
            model: "openrouter/free",
            prompt: nil
        )
    }

    @Test("до первого перевода keyRejectedAt — nil")
    func keyRejectedAtStartsNil() {
        let mock = MockTranslator(log: CallLog())
        let observer = KeyRejectionObservingTranslator(wrapping: mock)

        #expect(observer.keyRejectedAt == nil)
    }

    @Test(".keyRejected фиксирует момент отказа и пробрасывает ошибку дальше")
    func keyRejectedFailureIsRecordedAndRethrown() async {
        let mock = MockTranslator(log: CallLog(), result: .failure(.keyRejected))
        let observer = KeyRejectionObservingTranslator(wrapping: mock)

        await #expect(throws: TranslationFailure.keyRejected) {
            try await observer.translate(makeRequest())
        }

        #expect(observer.keyRejectedAt != nil)
    }

    @Test("любой другой отказ (.server) не трогает keyRejectedAt")
    func serverFailureDoesNotSetFlag() async {
        let mock = MockTranslator(log: CallLog(), result: .failure(.server))
        let observer = KeyRejectionObservingTranslator(wrapping: mock)

        await #expect(throws: TranslationFailure.server) {
            try await observer.translate(makeRequest())
        }

        #expect(observer.keyRejectedAt == nil)
    }

    @Test("успешный перевод проходит без изменений и не трогает keyRejectedAt")
    func successPassesThrough() async throws {
        let expected = TranslationResult(text: "hallo", modelID: "openrouter/free", cost: nil)
        let mock = MockTranslator(log: CallLog(), result: .success(expected))
        let observer = KeyRejectionObservingTranslator(wrapping: mock)

        let result = try await observer.translate(makeRequest())

        #expect(result == expected)
        #expect(observer.keyRejectedAt == nil)
    }

    @Test("clearRejection сбрасывает флаг после отказа")
    func clearRejectionResetsFlag() async {
        let mock = MockTranslator(log: CallLog(), result: .failure(.keyRejected))
        let observer = KeyRejectionObservingTranslator(wrapping: mock)

        _ = try? await observer.translate(makeRequest())
        #expect(observer.keyRejectedAt != nil)

        observer.clearRejection()
        #expect(observer.keyRejectedAt == nil)
    }

    // MARK: - Гонка clearRejection() и позднего .keyRejected (REV-41)

    @Test("clearRejection после старта запроса, но до его отказа — флаг не ставится")
    func clearRejectionBeforeLateFailureSuppressesFlag() async {
        let mock = MockTranslator(log: CallLog(), result: .failure(.keyRejected))
        // `holdUntilSignaled` имитирует запрос со старым ключом, который ещё летит к серверу,
        // когда человек уже нажал «Remove key»/сохранил новый ключ в «Integrations».
        mock.holdUntilSignaled()
        let observer = KeyRejectionObservingTranslator(wrapping: mock)

        async let requestOutcome = observer.translate(makeRequest())

        // `startedAt` внутри `translate` фиксируется до этой точки — запрос уже зарегистрирован
        // у мока, значит `startedAt` заведомо раньше `clearRejection()` ниже.
        while mock.requestedTexts.isEmpty {
            await Task.yield()
        }
        observer.clearRejection()
        mock.signal()
        _ = try? await requestOutcome

        #expect(observer.keyRejectedAt == nil)
    }

    @Test("отказ запроса, начатого после clearRejection — флаг ставится")
    func failureFromRequestStartedAfterClearStillSetsFlag() async {
        let mock = MockTranslator(log: CallLog(), result: .failure(.keyRejected))
        let observer = KeyRejectionObservingTranslator(wrapping: mock)

        // Очистка происходит первой — запрос ниже стартует заведомо после неё.
        observer.clearRejection()

        await #expect(throws: TranslationFailure.keyRejected) {
            try await observer.translate(makeRequest())
        }

        #expect(observer.keyRejectedAt != nil)
    }
}
