//
//  MockTranslator.swift
//  KekosoTests
//

import Foundation
@testable import Kekoso

// Собственный файл, а не часть `DictationCoordinatorTestSupport.swift` (тот уже стоит ровно
// на пределе длины линтера) и не часть `DictationCoordinatorTranslationTests.swift` (мок нужен
// ещё и `DictationCoordinatorTests.swift` — пресс `.translateDictation` там больше не проходит
// без настроенного переводчика).

/// Переводчик-двойник (`TextTranslating`) — под `NSLock`, тем же приёмом, что `CallLog`:
/// критические секции синхронны и короткие, лока через точку приостановки не держат.
///
/// `@unchecked Sendable`: состояние защищено вручную, а не изолировано актором — `translate(_:)`
/// вызывается с `MainActor` (`DictationCoordinator`), но сам тип должен пересекать границу
/// `Sendable` протокола `TextTranslating` без промежуточного актора.
nonisolated final class MockTranslator: TextTranslating, @unchecked Sendable {
    private let log: CallLog
    private let lock = NSLock()
    private var storedResult: Result<TranslationResult, TranslationFailure>
    private var requestsStorage: [TranslationRequest] = []

    /// Континуация «зависшего» перевода (AC14) — выставляется `holdUntilSignaled()`, снимается
    /// `signal()`. Ни выставление, ни снятие не происходят под удержанием лока во время `await`:
    /// сам `await withCheckedContinuation` не входит внутрь синхронной критической секции.
    private var pendingContinuation: CheckedContinuation<Void, Never>?
    private var isHolding = false

    init(
        log: CallLog,
        result: Result<TranslationResult, TranslationFailure> = .success(
            TranslationResult(text: "translated", modelID: "openrouter/free", cost: nil)
        )
    ) {
        self.log = log
        self.storedResult = result
    }

    /// Запросы по порядку — для REV-61 (снимок настроек на нажатии: язык и модель запроса).
    var requests: [TranslationRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requestsStorage
    }

    /// Тексты запросов по порядку — для AC15 (порядок постобработки относительно перевода).
    var requestedTexts: [String] { requests.map(\.text) }

    func setResult(_ result: Result<TranslationResult, TranslationFailure>) {
        lock.lock()
        storedResult = result
        lock.unlock()
    }

    /// Держит следующий `translate(_:)` до `signal()` — имитирует «зависший» сетевой запрос
    /// для AC14 (повторный `beginRecording` во время перевода должен быть проигнорирован).
    func holdUntilSignaled() {
        lock.lock()
        isHolding = true
        lock.unlock()
    }

    /// Отпускает запрос, задержанный `holdUntilSignaled()`.
    func signal() {
        lock.lock()
        let continuation = pendingContinuation
        pendingContinuation = nil
        lock.unlock()
        continuation?.resume()
    }

    func translate(_ request: TranslationRequest) async throws(TranslationFailure) -> TranslationResult {
        log.record("translate")
        // Критические секции — синхронными функциями, а не `lock()` вокруг `await`:
        // замок, переживший точку приостановки, снимается другим потоком (анти-паттерн
        // «`NSLock.lock()` внутри `async`» в памяти проекта).
        let holding = registerRequest(request)

        if holding {
            await withCheckedContinuation { continuation in
                park(continuation)
            }
        }

        switch currentResult() {
        case .success(let value):
            return value
        case .failure(let failure):
            throw failure
        }
    }

    private func registerRequest(_ request: TranslationRequest) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        requestsStorage.append(request)
        return isHolding
    }

    private func park(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        pendingContinuation = continuation
        lock.unlock()
    }

    private func currentResult() -> Result<TranslationResult, TranslationFailure> {
        lock.lock()
        defer { lock.unlock() }
        return storedResult
    }

}
