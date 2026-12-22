//
//  AppEnvironmentTranslationTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты сборки перевода в `AppEnvironment` (Task 16, R10, R14, R18, R23, AC18).
///
/// Тестовый хост — синтетический прогон (`XCTestConfigurationFilePath` выставлен всегда), поэтому
/// `AppEnvironment(appState:)` собирает `translation` только по ветке `synthetic: true` —
/// ни один тест здесь не может (и не должен) наблюдать боевую ветку `makeTranslationServices`
/// иначе как вызовом её напрямую (см. `realBranchBuildsOpenRouterTranslatorWithoutNetworkCall`):
/// касаться настоящего Keychain и сети OpenRouter из теста запрещено тем же правилом, что уже
/// действует для апдейтера и очереди файлов (`AppEnvironment.isSyntheticRun`).
@MainActor
@Suite("Сборка перевода в AppEnvironment")
struct AppEnvironmentTranslationTests {
    /// Изолированный `UserDefaults(suiteName:)` — тем же приёмом, что `AppEnvironmentMCPTests`:
    /// `translationReadiness()` читает `AppPreferences`, и без изоляции параллельные тесты Swift
    /// Testing делили бы ключи перевода в `.standard` друг с другом (REV-15).
    private func makeIsolatedDefaults() -> (UserDefaults, () -> Void) {
        let suiteName = "AppEnvironmentTranslationTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Не удалось создать UserDefaults(suiteName:) для теста")
            return (.standard, {})
        }
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    // MARK: - Синтетический прогон (AC18, R23)

    @Test("под тестами контур перевода собирается без Keychain и без API")
    func syntheticRunAssemblesWithoutKeychainOrAPI() {
        let environment = AppEnvironment(appState: AppState())

        #expect(environment.translation.translator == nil)
        #expect(environment.translation.api == nil)
        #expect(environment.translation.apiKeyStore is MemoryAPIKeyStore)
        // REV-23: без переводчика некому отвергать ключ — наблюдатель тоже `nil`.
        #expect(environment.translation.keyRejection == nil)
    }

    // MARK: - Настройки перевода (R10, R14)

    @Test("без сохранённого ключа перевод не готов")
    func translationSettingsIsNilWithoutStoredKey() {
        let environment = AppEnvironment(appState: AppState())

        #expect(environment.translationReadiness() == .notConfigured)
    }

    @Test("после записи ключа готовность перевода несёт умолчания AppPreferences")
    func translationSettingsReflectsPreferencesAfterKeyIsWritten() throws {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }
        let environment = AppEnvironment(appState: AppState(), defaults: defaults)

        try environment.translation.apiKeyStore.write("sk-or-v1-test")

        let expected = TranslationSettings(
            sourceLanguage: nil,
            targetLanguage: .english,
            model: TranslationLogic.defaultModel,
            prompt: nil
        )
        #expect(environment.translationReadiness() == .ready(expected))
    }

    // MARK: - REV-24: Keychain недоступен — не «ключа нет»

    /// Ошибка чтения Keychain не должна выглядеть как «ключа нет» (REV-24) — второй текст
    /// зовёт добавить ключ, который у человека, возможно, уже есть; `ThrowingAPIKeyStore` (общий фейк)
    /// стоит на месте настоящего `KeychainAPIKeyStore` ровно затем, чтобы отличить эти две
    /// причины отказа без живого сбоя Security.framework.
    @Test("сбой чтения Keychain отличается от отсутствия ключа")
    func translationReadinessDistinguishesKeychainFailureFromMissingKey() {
        let environment = AppEnvironment(appState: AppState())
        environment.translation.apiKeyStore = ThrowingAPIKeyStore()

        #expect(environment.translationReadiness() == .keychainUnavailable)
    }

    // MARK: - Боевая ветка сборки (R18)

    @Test("боевая ветка makeTranslationServices оборачивает OpenRouterTranslator наблюдателем без сетевого вызова")
    func realBranchBuildsOpenRouterTranslatorWithoutNetworkCall() {
        // `synthetic: false` напрямую, а не через `AppEnvironment(appState:)`: тестовый хост
        // всегда synthetic (см. doc-комментарий сьюта), а сама сборка ниже — только вызовы
        // конструкторов (`URLSessionOpenRouterAPI.init`, `KeychainAPIKeyStore.init`,
        // `OpenRouterTranslator.init`), ни один из них не открывает сокет и не читает Keychain.
        //
        // `translator` теперь — `KeyRejectionObservingTranslator` (REV-23), не голый
        // `OpenRouterTranslator`: декоратор оборачивает его ради статуса ключа в «Integrations»,
        // и `keyRejection` — тот же самый экземпляр, которым обёрнут `translator`.
        let services = AppEnvironment.makeTranslationServices(synthetic: false)

        #expect(services.translator is KeyRejectionObservingTranslator)
        #expect(services.keyRejection != nil)
        #expect(services.api != nil)
    }

    // MARK: - Секции раздела (Task 17, REV-9)

    @Test("раздел интеграций собирается и помечен isPlaceholder на синтетическом прогоне")
    func integrationsSectionAssemblesOnSyntheticPlaceholder() {
        let environment = AppEnvironment(appState: AppState())
        let sections = environment.integrationsSection

        #expect(sections.isPlaceholder)
        _ = sections.integrations()
    }

    @Test("боевая сборка раздела интеграций идёт через настоящую фабрику и не помечена isPlaceholder")
    func integrationsSectionIsNotPlaceholderOnRealBranch() {
        // Боевые сервисы (`synthetic: false`) — только конструкторы, ни сети, ни Keychain (тот же
        // приём, что `realBranchBuildsOpenRouterTranslatorWithoutNetworkCall`); фабрика — та самая
        // `makeIntegrationsSection(from:)`, которой пользуется свойство `integrationsSection`.
        let services = AppEnvironment.makeTranslationServices(synthetic: false)
        let sections = AppEnvironment.makeIntegrationsSection(from: services)

        #expect(!sections.isPlaceholder)
        _ = sections.integrations()
    }
}

// MARK: - REV-25: keyPresence различает три исхода чтения ключа

extension AppEnvironmentTranslationTests {
    @Test("keyPresence: сбой Keychain — .unknown, а не «ключа нет» (REV-25)")
    func keyPresenceIsUnknownWhenKeychainThrows() {
        #expect(AppEnvironment.keyPresence(from: ThrowingAPIKeyStore()) == .unknown)
    }

    @Test("keyPresence: пустое хранилище — .absent, сохранённый ключ — .present")
    func keyPresenceDistinguishesAbsentFromPresent() throws {
        let store = MemoryAPIKeyStore()
        #expect(AppEnvironment.keyPresence(from: store) == .absent)
        try store.write("sk-or-v1-test")
        #expect(AppEnvironment.keyPresence(from: store) == .present)
    }
}
