//
//  KeyRejectionObservingTranslator.swift
//  Kekoso
//

import Foundation

/// Декоратор поверх `TextTranslating` (REV-23), который замечает `.keyRejected` во время
/// диктовки и держит момент последнего отказа, чтобы карточка «Integrations» узнала о нём без
/// ручного нажатия «Verify». Раньше 401, случившийся во время перевода, уходил только в
/// системное уведомление (`announce`) — карточка при следующем открытии всё ещё показывала
/// «Verified», хотя ключ уже был отвергнут сервером.
///
/// Композиция, а не правка `OpenRouterTranslator` (research.md, Key Patterns «Композиция
/// вместо разветвления»): наблюдение за статусом ключа — забота вызывающей стороны
/// (`AppEnvironment`/`IntegrationsView`), а не самого HTTP-клиента, который уже отвечает
/// за собственный набор решений (ретраи, разбор ответа).
///
/// `NSLock`, а не `actor`: тип `nonisolated`, обязан вызываться из `DictationCoordinator`
/// (`MainActor`) без промежуточного `await`, а критическая секция — синхронное присваивание
/// одной переменной, не пересекающее точку приостановки (анти-паттерн «`NSLock` поверх `await`»
/// из памяти проекта).
nonisolated final class KeyRejectionObservingTranslator: TextTranslating, @unchecked Sendable {
    private let wrapped: any TextTranslating
    private let lock = NSLock()
    private var storedKeyRejectedAt: Date?

    /// Момент последнего `clearRejection()` — по умолчанию `.distantPast`, чтобы отказ запроса,
    /// начатого до первой очистки, ставил флаг как и раньше (REV-41).
    private var clearedAt = Date.distantPast

    init(wrapping wrapped: any TextTranslating) {
        self.wrapped = wrapped
    }

    /// Момент последнего `.keyRejected` — `nil`, если с последнего `clearRejection()` ключ ни
    /// разу не был отвергнут сервером. `IntegrationsViewLogic.initialStatus` читает это значение
    /// (через замыкание `keyRejected: () -> Bool`) при открытии раздела.
    var keyRejectedAt: Date? {
        lock.lock()
        defer { lock.unlock() }
        return storedKeyRejectedAt
    }

    /// Сбрасывает флаг — вызывается после того, как сохранённый ключ в Keychain действительно
    /// сменился: успешным «Verify» или нажатием «Remove key» в «Integrations» (REV-23, REV-43).
    /// Запоминает момент очистки (REV-41): запрос, начатый до него, не должен ставить флаг
    /// заново, если он отвергнут уже после — старый ключ, чей отказ долетел с опозданием, не
    /// должен затирать более свежее «ключа больше нет / ключ новый».
    func clearRejection() {
        lock.lock()
        defer { lock.unlock() }
        storedKeyRejectedAt = nil
        clearedAt = Date()
    }

    /// `startedAt` фиксируется до `await wrapped.translate(request)` (REV-41) — если за время
    /// запроса подоспел `clearRejection()`, отказ этого запроса больше не описывает текущее
    /// состояние (человек мог успеть удалить или заменить ключ, пока старый запрос ещё летел
    /// со старым ключом) и не должен ставить флаг заново. Сравнение — под замком, синхронно, не
    /// пересекает точку приостановки (анти-паттерн «`NSLock` поверх `await`» из памяти проекта).
    func translate(_ request: TranslationRequest) async throws(TranslationFailure) -> TranslationResult {
        let startedAt = Date()
        do {
            return try await wrapped.translate(request)
        } catch {
            if error == .keyRejected {
                lock.lock()
                if startedAt > clearedAt {
                    storedKeyRejectedAt = Date()
                }
                lock.unlock()
            }
            throw error
        }
    }
}
