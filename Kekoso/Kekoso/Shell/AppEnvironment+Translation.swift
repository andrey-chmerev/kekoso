//
//  AppEnvironment+Translation.swift
//  Kekoso
//

import Foundation
import os

/// Контур перевода (R10, R14, R18, R23), собранный из настоящих реализаций — вынесен из
/// `AppEnvironment.swift` отдельным файлом тем же приёмом, что MCP, словарь и смена модели: точка
/// сборки приложения читается списком зависимостей, а не разрастается логикой подсистем.
///
/// Переводчик, хранилище ключа, каталог моделей
/// и транспорт всегда собираются вместе, одной веткой `synthetic`/боевой. `translator`/`catalog` —
/// `var`, потому что оба уже сейчас читаются из `AppEnvironment` только через это свойство и
/// больше никогда не переприсваиваются после `makeTranslationServices(synthetic:)`; `api` — `let`,
/// потому что от него требуется совпадать с транспортом внутри `translator`, и мутировать им
/// незачем. `apiKeyStore` — `var` (REV-24): боевой код его не переприсваивает, но
/// `AppEnvironmentTranslationTests` подменяет хранилище на отказывающее при чтении, чтобы
/// проверить ветку `.keychainUnavailable` в `translationReadiness()` — `MemoryAPIKeyStore`
/// синтетического прогона такого сбоя не умеет вовсе.
@MainActor
final class TranslationServices {
    /// `nil` в синтетическом прогоне и на канве превью (AC18) — диктовка с переводом там не
    /// нужна, а `DictationCoordinator.translationReadiness` и так не запускает перевод без ключа.
    var translator: (any TextTranslating)?

    /// Всегда собрано — под `isSyntheticRun` это `MemoryAPIKeyStore`, иначе `KeychainAPIKeyStore`.
    /// `IntegrationsView` пишет и читает ключ через это же хранилище, поэтому `nil` здесь не
    /// бывает: раздел «Интеграции» обязан быть работоспособен даже без сети (сохранить ключ можно
    /// офлайн, проверить — нет).
    var apiKeyStore: any APIKeyStoring

    /// `nil`, если `OpenRouterModelCatalogStore.defaultFileURL()` не нашёл Application Support
    /// (см. `makeTranslationServices(synthetic:)`) — каталог удобство пикера моделей, не
    /// зависимость (research.md, «Ключевые решения»).
    var catalog: OpenRouterModelCatalogStore?

    /// Тот же транспорт, что и внутри `translator`, отдельным свойством — `IntegrationsView`
    /// (проверка ключа, `GET /key`) и `integrationsSection` нужен именно `OpenRouterAPI`, а не
    /// собранный вокруг него `TextTranslating`.
    let api: (any OpenRouterAPI)?

    /// Наблюдатель за отказом ключа во время диктовки (REV-23) — тот же экземпляр, которым
    /// обёрнут `translator`. `nil` в синтетическом прогоне: там нет ни переводчика, ни сети,
    /// которая могла бы отвергнуть ключ. `IntegrationsView` читает `keyRejectedAt` через
    /// замыкание `keyRejected`, а после успешного «Verify» вызывает `clearRejection()`.
    let keyRejection: KeyRejectionObservingTranslator?

    init(
        translator: (any TextTranslating)?,
        apiKeyStore: any APIKeyStoring,
        catalog: OpenRouterModelCatalogStore?,
        api: (any OpenRouterAPI)?,
        keyRejection: KeyRejectionObservingTranslator? = nil
    ) {
        self.translator = translator
        self.apiKeyStore = apiKeyStore
        self.catalog = catalog
        self.api = api
        self.keyRejection = keyRejection
    }
}

extension AppEnvironment {
    /// Собирает контур перевода под тем же флагом `isSyntheticRun`, что апдейтер и очередь
    /// файлов (см. их doc-комментарии в `AppEnvironment.swift`): тестовый прогон и канва превью
    /// не должны трогать ни Keychain, ни сеть OpenRouter (AC18) — `synthetic` отдаёт хранилище
    /// ключа в памяти и не создаёт ни API, ни переводчика, ни каталога.
    ///
    /// Сбой `OpenRouterModelCatalogStore.defaultFileURL()` (Application Support недоступен) не
    /// останавливает сборку переводчика целиком — каталог моделей вырождается в `nil` и в лог
    /// уходит статус, а API и переводчик собираются как обычно: пикер моделей в `TranslationView`
    /// остаётся рабочим на ручном вводе id (R6). Переводчик всё же читает каталог (REV-3), но
    /// только его дисковый снимок через `cachedSupportedParameters(forModel:)`, а без каталога
    /// замыкание отдаёт `nil` — тот же безопасный дефолт «неизвестно», что и на новой модели вне
    /// снимка (см. doc-комментарий инициализатора `OpenRouterTranslator`).
    static func makeTranslationServices(synthetic: Bool) -> TranslationServices {
        guard !synthetic else {
            return TranslationServices(translator: nil, apiKeyStore: MemoryAPIKeyStore(), catalog: nil, api: nil)
        }

        let apiKeyStore = KeychainAPIKeyStore()
        let api = URLSessionOpenRouterAPI()

        let catalog: OpenRouterModelCatalogStore?
        do {
            let fileURL = try OpenRouterModelCatalogStore.defaultFileURL()
            catalog = OpenRouterModelCatalogStore(api: api, fileURL: fileURL)
        } catch {
            Logger(subsystem: "app.kekoso.Kekoso", category: "translation").error("""
                model catalog store not assembled: Application Support is unavailable: \
                \(String(describing: error), privacy: .public)
                """)
            catalog = nil
        }

        // REV-3: `cachedSupportedParameters` читает только диск, без сети — тот же гейт,
        // который `catalog == nil` (Application Support недоступен) уже вырождает в `nil`
        // ("неизвестно" → отправить `temperature` по умолчанию, см. doc-комментарий инициализатора
        // `OpenRouterTranslator`).
        //
        // Обёрнут в `KeyRejectionObservingTranslator` (REV-23): координатор диктовки не различает
        // причины отказа отдельно от `TranslationFailure`, поэтому статус ключа в «Integrations»
        // обязан узнавать о 401 тем же путём, каким идёт сам перевод, а не через отдельный
        // сетевой вызов после каждой диктовки.
        let keyRejection = KeyRejectionObservingTranslator(wrapping: OpenRouterTranslator(
            api: api,
            keyStore: apiKeyStore,
            supportedParameters: { model in await catalog?.cachedSupportedParameters(forModel: model) }
        ))

        return TranslationServices(
            translator: keyRejection,
            apiKeyStore: apiKeyStore,
            catalog: catalog,
            api: api,
            keyRejection: keyRejection
        )
    }

    /// Готовность перевода (R10, REV-24) для `DictationCoordinator.translationReadiness` —
    /// `.notConfigured`, если ключа ещё нет: диктовка с переводом не может начаться без него
    /// (R14, AC18), и это решение обязано остаться внутри окружения, а не размазаться по
    /// координатору. `.keychainUnavailable` — отдельно от `.notConfigured` (REV-24): хоткей и
    /// карточка «Integrations» не должны звать человека добавить ключ, который у него, возможно,
    /// уже есть, а Keychain всего лишь не ответил с первой попытки.
    ///
    /// Тонкое отображение `APIKeyStoring.readState()` (REV-42) поверх `TranslationReadiness`.
    /// Вызывается заново при каждом обращении, а не кэшируется — ключ может быть сохранён или
    /// удалён в «Интеграциях» между двумя диктовками (тот же довод, что у
    /// `OpenRouterTranslator.readAPIKey()`); ошибка чтения уже залогирована внутри `readState()`
    /// по тому же правилу, что и у самого переводчика — здесь второй раз не логируется.
    func translationReadiness() -> TranslationReadiness {
        switch translation.apiKeyStore.readState() {
        case .present:
            return .ready(preferences.translationSettings())
        case .absent:
            return .notConfigured
        case .unreadable:
            return .keychainUnavailable
        }
    }

    var providerConnections: ProviderConnections {
        guard !Self.isSyntheticRun else { return .preview }
        let rewriter = dictationRewriter
        return ProviderConnections(
            claudeKey: rewriter.claudeKey, localKey: rewriter.local.key,
            account: { try await RewriteCLI.account($0, login: $1) },
            checkKey: { try await ProviderConnections.checkAccess($0, key: $1) }
        )
    }

    var integrationsSection: IntegrationsSection {
        Self.makeIntegrationsSection(
            from: translation, connections: providerConnections,
            setup: pendingIntegration, consume: { [weak self] id in
                if self?.pendingIntegration?.id == id { self?.pendingIntegration = nil }
            },
            onKeyVerified: { [weak self] in self?.recordingNotices?.requestPermissionIfNeeded() }
        )
    }

    /// Статическая сборка — ради теста боевой ветки: в тестовом хосте `AppEnvironment` всегда
    /// синтетический (`api == nil`), и через свойство до ветки `isPlaceholder: false` не дойти.
    ///
    /// `onKeyVerified` (REV-57) — момент спросить разрешение на уведомления: отказы перевода
    /// и «перевод не настроен» уходят через `recordingNotices`, который без разрешения молчит.
    static func makeIntegrationsSection(
        from translation: TranslationServices,
        connections: ProviderConnections = .preview,
        setup: IntegrationSetup? = nil, consume: @escaping (UUID) -> Void = { _ in },
        onKeyVerified: @escaping () -> Void = {}
    ) -> IntegrationsSection {
        guard let api = translation.api else {
            return .placeholder
        }
        let apiKeyStore = translation.apiKeyStore

        let keyRejection = translation.keyRejection

        return IntegrationsSection(
            integrations: {
                // `keyRejected`/`onStoredKeyChanged` (REV-23, REV-43): карточка узнаёт о 401,
                // случившемся во время диктовки, через тот же декоратор, которым обёрнут
                // `translator`, а не отдельным сетевым походом при каждом открытии раздела;
                // сброс срабатывает и на успешный «Verify», и на «Remove key».
                IntegrationsView(
                    api: api,
                    connections: connections, setup: setup, consume: consume,
                    store: apiKeyStore,
                    onKeyChanged: {},
                    keyRejected: { keyRejection?.keyRejectedAt != nil },
                    onStoredKeyChanged: { keyRejection?.clearRejection() },
                    onKeyVerified: onKeyVerified
                )
            },
            isPlaceholder: false, setup: setup
        )
    }

    /// Присутствие ключа OpenRouter для профилей —
    /// тонкое отображение `APIKeyStoring.readState()`: различает «ключа нет» от «Keychain не
    /// ответил», а ошибка чтения уже залогирована внутри `readState()`, второй раз здесь не
    /// логируется. `internal`, а не `private`: ветка `.unknown` — суть REV-25, и её обязан
    /// видеть тест.
    static func keyPresence(from store: any APIKeyStoring) -> TranslationViewLogic.KeyPresence {
        switch store.readState() {
        case .present:
            return .present
        case .absent:
            return .absent
        case .unreadable:
            return .unknown
        }
    }
}

struct IntegrationsSection {
    let integrations: () -> IntegrationsView

    /// `true` только у `placeholder` — синтетический прогон и канва превью без живого API
    /// (REV-9): тест сборки секций обязан различать «собраны дефолтные вьюхи без контура» от
    /// «собраны вьюхи вокруг настоящего `api`», а не просто проверять, что фабрики не падают.
    let isPlaceholder: Bool
    var setup: IntegrationSetup?

    /// Для превью и тестов `MainWindowView` (Task 17): опирается на дефолтные `init` вьюх
    /// (Task 12/13), которые сами не трогают ни Keychain, ни сеть.
    static let placeholder = IntegrationsSection(
        integrations: { IntegrationsView() },
        isPlaceholder: true
    )
}
