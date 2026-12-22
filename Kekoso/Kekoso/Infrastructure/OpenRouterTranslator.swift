//
//  OpenRouterTranslator.swift
//  Kekoso
//

import Foundation
import os

/// Реализация `TextTranslating` поверх `OpenRouterAPI` — единственное место, где решения
/// `TranslationLogic`/`TranslationResponseLogic` (промпт, бюджет токенов, разбор ответа, политика
/// ретраев) соединяются с реальным HTTP-вызовом.
///
/// **Ключ читается на каждый вызов `translate`, а не один раз в `init`** (R10): пользователь
/// может сменить или отозвать ключ в «Интеграциях» между двумя диктовками, и следующий перевод
/// обязан увидеть это без пересборки приложения или отдельного `reloadTranslation()` — снимку
/// неоткуда было бы взяться свежим, если бы ключ лёг в свойство один раз.
///
/// **Каталог моделей (`OpenRouterModelCatalogStore`) не проверяет живость модели для этого типа**:
/// перевод отправляет `request.model` тем же, каким его выбрал пользователь в пикере (или дефолт
/// `openrouter/free`), и не проверяет его живость перед запросом — недоступная модель проявляется
/// как обычный отказ `/chat/completions` (400/404 → `.modelUnavailable`, см.
/// `TranslationResponseLogic.failure`), без отдельного похода в каталог перед каждой диктовкой.
/// Единственное, что каталог даёт этому типу — снимок `supportedParameters` через замыкание того
/// же имени (REV-3, R15), чтобы решить, слать ли `temperature`; сам каталог (сеть, TTL, диск)
/// сюда не инжектируется, только чистое чтение снимка.
nonisolated final class OpenRouterTranslator: TextTranslating {
    /// `max_completion_tokens` растёт с длиной входа (`TranslationLogic.completionBudget`),
    /// а температура — фиксированная константа контракта (R15): перевод должен быть
    /// детерминированным настолько, насколько это позволяет модель, а не творческим.
    private static let temperature = 0.2

    /// Гейт по `supported_parameters` (REV-3, R15): `nil` — список неизвестен, шлём константу
    /// как прежде; список без `"temperature"` — модель явно её не поддерживает, поле опускается
    /// (`OpenRouterChatRequest.temperature: Double?` не сериализуется при `nil`); список с
    /// `"temperature"` — шлём как обычно. Чистая функция, а не ветвление внутри `performAttempt`,
    /// ради теста без сети и без фейкового `OpenRouterAPI`.
    private static func temperature(forSupportedParameters params: [String]?) -> Double? {
        guard let params else {
            return temperature
        }
        return params.contains("temperature") ? temperature : nil
    }

    /// Укороченный промпт для повтора после отказа модели переводить (R9, Edge Cases: «Модель
    /// отказалась переводить → один ретрай с укороченным промптом»). Несёт только инструкцию
    /// перевода — без блока очистки речи из `TranslationLogic.defaultPrompt`, который мог
    /// спровоцировать отказ (например, модель прочитала «Remove hesitation sounds…» как то, что
    /// просят у неё самой). `TranslationLogic.buildMessages` дописывает `guardScaffold` в конец
    /// `system` для любого промпта, включая этот — охранник остаётся действующим и на укороченном
    /// повторе.
    private static let shortPrompt = "Translate the user message into {{target_language}}."

    private let api: any OpenRouterAPI
    private let keyStore: any APIKeyStoring
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let supportedParameters: @Sendable (String) async -> [String]?
    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "translation")

    /// `sleep` — параметр, а не `Task.sleep` напрямую внутри: тесты ретраев (backoff 1 с / 2 с,
    /// `Retry-After`) обязаны видеть запрошенные интервалы без реального ожидания секунд.
    ///
    /// `supportedParameters` (REV-3, R15) — снимок `OpenRouterModel.supportedParameters` для
    /// данной модели, без сети: `AppEnvironment` подключает его к
    /// `OpenRouterModelCatalogStore.cachedSupportedParameters(forModel:)`, которая читает только
    /// диск. `nil` — модель неизвестна вызывающей стороне (роутер вроде `openrouter/free`, алиас
    /// `~…`, модель вне каталога или каталог ещё не собран) и тогда `temperature` посылается как
    /// прежде: молчание каталога не повод менять поведение по умолчанию. Непустой список без
    /// `"temperature"` — модель явно объявила, чего не поддерживает, и тогда поле опускается,
    /// а не шлётся `null` (Pitfall: 400 на модели, отвергающей параметр).
    init(
        api: any OpenRouterAPI,
        keyStore: any APIKeyStoring,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        supportedParameters: @escaping @Sendable (String) async -> [String]? = { _ in nil }
    ) {
        self.api = api
        self.keyStore = keyStore
        self.sleep = sleep
        self.supportedParameters = supportedParameters
    }

    // MARK: - TextTranslating

    func translate(_ request: TranslationRequest) async throws(TranslationFailure) -> TranslationResult {
        let apiKey = try readAPIKey()
        let sourceLanguageName = request.sourceLanguage.map(Self.englishName(for:))
        let targetLanguageName = Self.englishName(for: request.targetLanguage)

        var messages = TranslationLogic.buildMessages(
            prompt: request.prompt,
            sourceLanguage: sourceLanguageName,
            targetLanguage: targetLanguageName,
            text: request.text
        )
        // `hasRetriedShortPrompt` — отдельное состояние, не производное от `attempt` (REV-21):
        // сетевой ретрай мог уже сдвинуть общий счётчик к моменту, когда модель впервые
        // отказалась переводить, а укороченный промпт обязан достаться отказу ровно один раз
        // вне зависимости от этого.
        var state = AttemptState(attempt: 1, hasRetriedShortPrompt: false)

        while true {
            switch await performAttempt(
                model: request.model,
                messages: messages,
                apiKey: apiKey,
                inputLength: request.text.count,
                state: state
            ) {
            case .success(let result):
                return result
            case .giveUp(let failure):
                throw failure
            case .retryAfter(let delay):
                await sleep(delay)
                state = AttemptState(attempt: state.attempt + 1, hasRetriedShortPrompt: state.hasRetriedShortPrompt)
            case .retryWithShortPrompt:
                messages = TranslationLogic.buildMessages(
                    prompt: Self.shortPrompt,
                    sourceLanguage: sourceLanguageName,
                    targetLanguage: targetLanguageName,
                    text: request.text
                )
                state = AttemptState(attempt: state.attempt + 1, hasRetriedShortPrompt: true)
            }
        }
    }

    // MARK: - Ключ (R10, R13)

    /// Читает ключ прямо из Keychain при каждом вызове `translate` — через `readState()`, ту же
    /// единую точку классификации (REV-42), которой пользуется `translationReadiness()`: «ключа
    /// нет» и «Keychain не ответил» — разные диагнозы для человека (REV-37), и второе, реальное
    /// для сети чтение не имеет права схлопывать их в один `.notConfigured` (LOGIC-2, раунд 4) —
    /// иначе при транзиентном сбое между стартом сессии и отправкой запроса человек с сохранённым
    /// ключом слышал бы «добавьте ключ». Ошибка чтения логируется внутри `readState()`.
    private func readAPIKey() throws(TranslationFailure) -> String {
        switch keyStore.readState() {
        case .present(let stored):
            return stored
        case .absent:
            throw .notConfigured
        case .unreadable:
            throw .keychainUnavailable
        }
    }

    // MARK: - Одна попытка запроса

    /// Итог одной попытки `chatCompletion` — либо результат, либо что делать дальше: сдаться,
    /// подождать и повторить тем же телом, либо повторить с укороченным `system`. Отдельный
    /// случай `retryWithShortPrompt`, а не общий `retryAfter(0)` — по той же причине, что
    /// у `TranslationResponseLogic.RetryDecision`: он меняет тело следующего запроса, а не
    /// только момент отправки.
    private enum AttemptOutcome {
        case success(TranslationResult)
        case giveUp(TranslationFailure)
        case retryAfter(TimeInterval)
        case retryWithShortPrompt
    }

    /// Счётчик попыток и флаг короткого промпта поперёк цепочки `performAttempt` → `outcome` →
    /// `decide` — один параметр вместо двух россыпью в каждой функции (REV-21), тот же приём,
    /// что `TranslationResponseLogic.HTTPFailureContext`: `hasRetriedShortPrompt` не выводится
    /// из `attempt` и обязано путешествовать рядом с ним, а не пересчитываться на каждом шаге.
    private struct AttemptState {
        let attempt: Int
        let hasRetriedShortPrompt: Bool
    }

    private func performAttempt(
        model: String,
        messages: [TranslationLogic.ChatMessage],
        apiKey: String,
        inputLength: Int,
        state: AttemptState
    ) async -> AttemptOutcome {
        let params = await supportedParameters(model)
        let body = OpenRouterChatRequest(
            model: model,
            messages: messages.map { OpenRouterChatMessage(role: $0.role, content: $0.content) },
            temperature: Self.temperature(forSupportedParameters: params),
            maxCompletionTokens: TranslationLogic.completionBudget(forInputLength: inputLength)
        )

        do {
            let response = try await api.chatCompletion(body, apiKey: apiKey)
            return outcome(forResponse: response, model: model, inputLength: inputLength, state: state)
        } catch let requestError as OpenRouterRequestError {
            return outcome(forRequestError: requestError, model: model, state: state)
        } catch let urlError as URLError {
            logger.error("""
                chat/completions: транспортная ошибка \(urlError.code.rawValue, privacy: .public), \
                попытка \(state.attempt, privacy: .public)
                """)
            return decide(TranslationResponseLogic.failure(urlError: urlError), retryAfter: nil, state: state)
        } catch {
            logger.error("""
                chat/completions: непредвиденная ошибка транспорта, \
                попытка \(state.attempt, privacy: .public)
                """)
            return decide(.network, retryAfter: nil, state: state)
        }
    }

    private func outcome(
        forResponse response: OpenRouterChatResponse,
        model: String,
        inputLength: Int,
        state: AttemptState
    ) -> AttemptOutcome {
        let choice = response.choices?.first
        let processed = TranslationResponseLogic.postProcess(
            content: choice?.message?.content,
            finishReason: choice?.finishReason,
            inputLength: inputLength
        )
        switch processed {
        case .success(let text):
            // AC10: модель по умолчанию — алиас, роутер сам подбирает конкретную бесплатную
            // модель; в трассу и историю обязан уйти id из ответа, не то, что было запрошено.
            let modelID = response.model ?? model
            logger.info("""
                chat/completions: успех, модель \(modelID, privacy: .public), \
                попыток \(state.attempt, privacy: .public)
                """)
            return .success(TranslationResult(text: text, modelID: modelID, cost: response.usage?.cost))
        case .failure(let failure):
            logger.error("""
                chat/completions: отказ постобработки, попытка \(state.attempt, privacy: .public)
                """)
            return decide(failure, retryAfter: nil, state: state)
        }
    }

    private func outcome(
        forRequestError requestError: OpenRouterRequestError,
        model: String,
        state: AttemptState
    ) -> AttemptOutcome {
        logger.error("""
            chat/completions: статус \(requestError.statusCode, privacy: .public), \
            error_type \(requestError.errorType ?? "-", privacy: .public), \
            попытка \(state.attempt, privacy: .public)
            """)
        // Pitfall 1: генерация уже началась, HTTP-статус (200) уже не несёт сигнала. `hasBodyError`
        // приходит от API как есть, а не выводится здесь из `requestError.statusCode == 200`
        // (REV-45): та проверка ломалась именно тогда, когда `throwIfFailed` уже подставил
        // `error.code` из тела в `statusCode` (REV-28) — например `0` — и `== 200` больше не
        // отличал «был 200» от «был 0». `URLSessionOpenRouterAPI.throwIfFailed` знает настоящий
        // транспортный статус в момент разбора тела и решает `hasBodyError` там, до подстановки.
        let context = TranslationResponseLogic.HTTPFailureContext(
            statusCode: requestError.statusCode,
            errorType: requestError.errorType,
            hasBodyError: requestError.hasBodyError,
            hasRateLimitHeaders: requestError.hasRateLimitHeaders,
            retryAfter: requestError.retryAfter
        )
        let failure = TranslationResponseLogic.failure(context, model: model)
        return decide(failure, retryAfter: requestError.retryAfter, state: state)
    }

    private func decide(
        _ failure: TranslationFailure,
        retryAfter: TimeInterval?,
        state: AttemptState
    ) -> AttemptOutcome {
        let decision = TranslationResponseLogic.retryDecision(
            failure,
            attempt: state.attempt,
            retryAfter: retryAfter,
            hasRetriedShortPrompt: state.hasRetriedShortPrompt
        )
        switch decision {
        case .giveUp:
            return .giveUp(failure)
        case .retry(let after):
            return .retryAfter(after)
        case .retryWithShortPrompt:
            return .retryWithShortPrompt
        }
    }

    // MARK: - Языки для промпта

    /// Английское имя языка для подстановки в промпт — не `ASRLanguage.displayName`: оно
    /// локализовано под язык интерфейса (`Locale.localizedString(forLanguageCode:)`), а промпт
    /// не локализуется (R8) и обязан называть язык так, как его понимает модель («German», не
    /// «немецкий»). Код каталогу неизвестен (устаревший/чужой) — показываем сам код в верхнем
    /// регистре, тем же запасным вариантом, что и `displayName`.
    private static func englishName(for language: ASRLanguage) -> String {
        ASRLanguageCatalogue.entry(for: language)?.englishName ?? language.code.uppercased()
    }
}
