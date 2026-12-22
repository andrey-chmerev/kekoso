//
//  TextTranslating.swift
//  Kekoso
//

import Foundation

/// Один запрос на перевод продиктованного текста — снимок настроек на момент нажатия хоткея,
/// а не живая ссылка на `AppPreferences`. Пока идёт распознавание и перевод, пользователь может
/// успеть поменять язык или модель в настройках, и запрос обязан довести начатую фразу тем
/// провайдером и языком, с которым она началась — иначе середина диктовки переводится иначе,
/// чем конец.
nonisolated struct TranslationRequest: Sendable, Equatable {
    let text: String
    /// `nil` — определять язык источника автоматически (запрос не фиксирует его сам).
    let sourceLanguage: ASRLanguage?
    let targetLanguage: ASRLanguage
    /// Идентификатор модели OpenRouter, например `"openrouter/free"`.
    let model: String
    /// `nil` — использовать промпт по умолчанию (`TranslationLogic`).
    let prompt: String?
}

/// Успешный исход перевода.
///
/// `modelID` — фактическая модель из ответа, а не запрошенная: `openrouter/free` — алиас,
/// роутер выбирает конкретную бесплатную модель сам, и это надо знать для истории и логов.
nonisolated struct TranslationResult: Sendable, Equatable {
    let text: String
    let modelID: String
    /// `usage.cost` из ответа OpenRouter, в кредитах. `nil`, если поле не пришло.
    let cost: Double?
}

/// Причины, по которым перевод не состоялся — ровно то, что видно снаружи HTTP-транспорта
/// (`OpenRouterRequestError`) после разбора кода ответа и содержимого. `typed throws` вместо
/// общего `Error`: конвейер диктовки обязан различать «ключа нет вообще» (не предлагать перевод)
/// от «сеть моргнула» (вставить оригинал и сообщить причину) без `as?`-приведений на каждом шаге.
nonisolated enum TranslationFailure: Error, Equatable {
    /// Ключ OpenRouter не задан или не сохранён — переводить нечем.
    case notConfigured
    /// Чтение Keychain на этапе доставки (не старта) завершилось ошибкой — транзиентный сбой
    /// между принятым `admitRecording(action:)` и концом сессии; ключ может быть на месте, но
    /// сейчас неизвестно (REV-37) — тот же класс, что `TranslationReadiness.keychainUnavailable`
    /// (REV-24), пойманный на другом конце сессии. Не ретраится: повторное чтение Keychain —
    /// не задача политики ретраев сетевого ответа.
    case keychainUnavailable
    /// `GET /key` или `POST /chat/completions` вернули 401 — ключ отозван или неверен.
    case keyRejected
    /// Баланс аккаунта отрицательный — приходит и на бесплатные модели (402), см. research.md.
    case noCredits
    /// Дневная квота бесплатных моделей исчерпана (429 с `X-RateLimit-*`); `resetsAt` — момент
    /// сброса, если сервер его сообщил.
    case freeQuotaExhausted(resetsAt: Date?)
    /// 429 без `X-RateLimit-*` — провайдер перегружен, а не квота пользователя; `retryAfter` —
    /// значение заголовка `Retry-After`, если было.
    case rateLimited(retryAfter: TimeInterval?)
    /// Запрошенная модель недоступна или не существует у роутера.
    case modelUnavailable(String)
    /// Роутер под `provider.data_collection: "deny"` не нашёл подходящего провайдера для модели —
    /// отличается от `modelUnavailable` тем, что сама модель существует, но никто не готов
    /// обслужить её без сбора данных (research.md, Decision Log).
    case noProviderUnderPrivacy
    /// Модерация OpenRouter пометила продиктованный текст как ввод (HTTP 403,
    /// `metadata.flagged_input`, Pitfall 20) — сам текст нигде не логируется. Не ретраится ни
    /// на одной попытке: помеченный текст уже виден провайдеру, повторная отправка того же
    /// текста ничего не изменит (R16, REV-5) — в отличие от `.refused`, который всё ещё получает
    /// один ретрай с укороченным промптом.
    case inputFlagged
    /// Модель отказалась переводить (эвристика по тексту ответа) — уже после одного ретрая.
    case refused
    /// Ответ обрезан лимитом токенов (`finish_reason`).
    case truncated
    /// После постобработки текста не осталось (пустая строка).
    case empty
    /// Транспортная ошибка сети (нет соединения, DNS и т.п.).
    case network
    /// Запрос не уложился в таймаут (20 с для перевода, 10 с для сервисных).
    case timeout
    /// Сервер ответил 5xx после исчерпания ретраев.
    case server
}

/// Перевод продиктованного текста — за протоколом, чтобы конвейер диктовки (`DictationCoordinator`)
/// тестировался фейком транспорта, а не живым OpenRouter. В `Core/`, своим файлом, а не внутри
/// `DictationCoordinator.swift` — координатор уже у предела длины (`file_length` линтера).
///
/// `typed throws(TranslationFailure)`: список исходов перевода закрыт и перечислен целиком —
/// вызывающий код обязан обработать каждый вариант (вставить оригинал, показать причину), а не
/// один общий `catch` на всё подряд.
protocol TextTranslating: Sendable {
    func translate(_ request: TranslationRequest) async throws(TranslationFailure) -> TranslationResult
}

/// Настройки перевода на момент нажатия хоткея — снимок `AppPreferences`, а не живая ссылка.
///
/// `nil` целиком (а не отдельные поля) означает «перевод не настроен» — ключа ещё нет, поэтому
/// у самого перевода нет ни целевого языка, ни модели по умолчанию; частично отсутствующих
/// настроек не бывает, так как `targetLanguage`/`model` в `AppPreferences` всегда имеют значение
/// по умолчанию (см. spec.md ## Interfaces).
nonisolated struct TranslationSettings: Sendable, Equatable {
    let sourceLanguage: ASRLanguage?
    let targetLanguage: ASRLanguage
    let model: String
    let prompt: String?
}

/// Готовность перевода к запуску (REV-24) — различает две причины отказа, которые прежде обе
/// схлопывались в один и тот же `nil`: «ключа нет» (человек ещё не открывал Integrations) и
/// «Keychain не читается» (транзиентный сбой `SecItemCopyMatching`, ключ может быть на месте).
/// Хоткей перевода и карточка «Integrations» показывали для второго случая текст первого —
/// «добавьте ключ» вместо «попробуйте снова» — и это расходилось с реальностью ровно тогда,
/// когда человек уже добавил ключ, но чтение споткнулось.
nonisolated enum TranslationReadiness: Sendable, Equatable {
    /// Ключ на месте, настройки собраны — можно переводить.
    case ready(TranslationSettings)
    /// Ключа ещё нет — человек не открывал «Integrations» или удалил ключ оттуда.
    case notConfigured
    /// Чтение Keychain завершилось ошибкой — есть ключ или нет, сейчас неизвестно.
    case keychainUnavailable
}
