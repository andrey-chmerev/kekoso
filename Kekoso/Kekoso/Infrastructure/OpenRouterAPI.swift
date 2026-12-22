//
//  OpenRouterAPI.swift
//  Kekoso
//

import Foundation

/// Три ручки контура перевода за протоколом — тот же приём, что `LicenseAPI`: `OpenRouterTranslator`
/// (следующая задача волны) не знает про транспорт, а тесты не ходят в сеть.
nonisolated protocol OpenRouterAPI: Sendable {
    func keyInfo(apiKey: String) async throws -> OpenRouterKeyInfo
    func models(apiKey: String?) async throws -> [OpenRouterModel]
    func chatCompletion(_ body: OpenRouterChatRequest, apiKey: String) async throws -> OpenRouterChatResponse
}

/// Один HTTP-вызов — сырой транспорт под `OpenRouterAPI`, спрятанный за протоколом по тому же
/// шаблону, что `LicenseHTTPTransport`: тесты подменяют его фейком в памяти. Разбор кодов ответа
/// и JSON — забота вызывающей стороны, не транспорта.
nonisolated protocol OpenRouterHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (data: Data, response: HTTPURLResponse)
}

/// Отказ на уровне HTTP-вызова OpenRouter — до перевода в доменный `TranslationFailure`
/// (соседняя задача волны, не эта). Несёт то немногое, что нужно, чтобы решить, ретраить ли
/// запрос: `statusCode` (200 — если отказ пришёл в теле уже после начала генерации, Pitfall 1),
/// `errorType` — единственное стабильное поле по всей матрице отказов OpenRouter
/// (`error.metadata.error_type`), `retryAfter` — секунды из заголовка `Retry-After` на 429,
/// `hasRateLimitHeaders` — пришёл ли вообще `X-RateLimit-Remaining` (Pitfall 5: на успешных
/// ответах его не будет, квоту тогда узнают через `GET /key`, а не через этот заголовок).
/// Тело ошибки (`error.message`) намеренно не переносится ни одним полем этого типа — оно может
/// нести обратно текст пользователя (Pitfall 20, `metadata.flagged_input`), а `OpenRouterRequestError`
/// путешествует по стеку вплоть до `Logger.error` в `OpenRouterTranslator`; поле без потребителя —
/// это готовый случайный `String(describing:)` в лог, поэтому решение — не декодировать `message`
/// в это хранилище вовсе, а не «декодировать и не читать».
nonisolated struct OpenRouterRequestError: Error, Equatable {
    let statusCode: Int
    let errorType: String?
    /// Настоящий транспортный статус был 200, а тело всё равно несло `error` (Pitfall 1) —
    /// выставляется здесь же, транспортом, а не выводится позже из `statusCode` (REV-45):
    /// к моменту, когда классификация читает этот тип, `statusCode` уже мог замениться на
    /// `error.code` из тела (REV-28), и это значение может быть чем угодно, включая `0` —
    /// сравнивать его с `200`, чтобы понять «был ли это тот самый 200», больше нельзя.
    let hasBodyError: Bool
    let retryAfter: TimeInterval?
    let hasRateLimitHeaders: Bool

    /// Явный инициализатор, а не синтезированный memberwise (REV-45): у синтезированного
    /// каждое сохранённое свойство с телом по умолчанию выпадает из списка параметров целиком,
    /// а не становится параметром с умолчанием — значение нельзя было бы задать явно ни при
    /// одном вызове. Умолчание `false` у `hasBodyError` — только чтобы не раздувать вызовы этого
    /// инициализатора в файлах вне охвата фикса (`IntegrationsViewLogicTests`), где ошибка не о
    /// 200-м ответе с телом.
    init(
        statusCode: Int,
        errorType: String?,
        hasBodyError: Bool = false,
        retryAfter: TimeInterval?,
        hasRateLimitHeaders: Bool
    ) {
        self.statusCode = statusCode
        self.errorType = errorType
        self.hasBodyError = hasBodyError
        self.retryAfter = retryAfter
        self.hasRateLimitHeaders = hasRateLimitHeaders
    }
}

/// Реальный транспорт на `URLSession` — единственное место файла, которое трогает сеть.
/// Два профиля таймаута под одним типом, а не два похожих типа: сервисные проверки (`/key`,
/// `/models`) не в критическом пути диктовки и получают короткий срок (R17, 10/15 с — тот же
/// профиль, что `LicenseAPI`), а перевод — шаг внутри уже идущей сессии диктовки, которая до
/// этого ждала локальное распознавание, и получает более щедрый запас (20/25 с), чтобы не
/// обрубать медленную бесплатную модель на середине.
nonisolated struct URLSessionOpenRouterHTTPTransport: OpenRouterHTTPTransport {
    enum Profile {
        /// 10/15 с дублирует `LicenseAPI` намеренно, не по недосмотру (REV-35): то же
        /// техническое требование (короткая проверка не на критическом пути диктовки), не
        /// совпадение цифр. Лицензионный контур вне охвата фичи перевода (research.md
        /// ## Out of Scope) — общая константа имеет смысл при третьем потребителе с тем же
        /// профилем, не раньше.
        case service
        case translation

        var requestTimeout: TimeInterval {
            switch self {
            case .service: return 10
            case .translation: return 20
            }
        }

        var resourceTimeout: TimeInterval {
            switch self {
            case .service: return 15
            case .translation: return 25
            }
        }
    }

    private let session: URLSession

    init(profile: Profile) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = profile.requestTimeout
        configuration.timeoutIntervalForResource = profile.resourceTimeout
        session = URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest) async throws -> (data: Data, response: HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }
}

/// Клиент контура перевода на `URLSession` — единственный сетевой вызов в приложении, который
/// несёт текст пользователя. Стоит строго после локального распознавания и локальной
/// постобработки и вызывается только по явному действию «диктовка с переводом» (R13); обычная
/// диктовка этот тип вообще не видит. `URLError` (нет сети, обрыв, таймаут) пробрасывается как
/// есть — в отличие от `LicenseAPI`, здесь нет собственного «сервер молчит»: решение, что делать
/// с сетевым сбоем (ретрай, вставка исходного текста), принимает `TranslationLogic`/
/// `OpenRouterTranslator` (соседняя задача волны), не этот слой.
nonisolated struct URLSessionOpenRouterAPI: OpenRouterAPI {
    private let baseURL: URL
    private let serviceTransport: OpenRouterHTTPTransport
    private let translationTransport: OpenRouterHTTPTransport

    /// В продакшене — два реальных транспорта на разных профилях таймаута; в тестах — фейки,
    /// один и тот же фейк можно передать в оба параметра, если профиль таймаута тесту не важен.
    init(
        baseURL: URL = URLSessionOpenRouterAPI.defaultBaseURL,
        serviceTransport: OpenRouterHTTPTransport = URLSessionOpenRouterHTTPTransport(profile: .service),
        translationTransport: OpenRouterHTTPTransport = URLSessionOpenRouterHTTPTransport(profile: .translation)
    ) {
        self.baseURL = baseURL
        self.serviceTransport = serviceTransport
        self.translationTransport = translationTransport
    }

    /// Продакшн-адрес контура OpenRouter. `guard`/`preconditionFailure` вместо `!` — та же
    /// причина, что в `URLSessionLicenseAPI.defaultBaseURL`: `force_unwrapping` — ошибка
    /// линтера проекта без исключений, а значение заведомо валидно.
    private static var defaultBaseURL: URL {
        guard let url = URL(string: "https://openrouter.ai/api/v1") else {
            preconditionFailure("Некорректная константа baseURL клиента OpenRouter")
        }
        return url
    }

    // MARK: - OpenRouterAPI

    func keyInfo(apiKey: String) async throws -> OpenRouterKeyInfo {
        let request = makeGETRequest(path: "/key", apiKey: apiKey)
        let (data, response) = try await serviceTransport.send(request)
        try throwIfFailed(data: data, response: response)
        return try decode(OpenRouterKeyInfo.self, from: data, statusCode: response.statusCode)
    }

    /// `/models/user` при заданном ключе — каталог учитывает провайдеров, доступных именно этому
    /// аккаунту (провайдеры, чьи ключи подключены владельцем аккаунта OpenRouter, региональные
    /// ограничения); без ключа — общий `/models` (R6).
    func models(apiKey: String?) async throws -> [OpenRouterModel] {
        let path = apiKey == nil ? "/models" : "/models/user"
        let request = makeGETRequest(path: path, apiKey: apiKey)
        let (data, response) = try await serviceTransport.send(request)
        try throwIfFailed(data: data, response: response)
        let envelope = try decode(OpenRouterModelListEnvelope.self, from: data, statusCode: response.statusCode)
        return envelope.data
    }

    func chatCompletion(_ body: OpenRouterChatRequest, apiKey: String) async throws -> OpenRouterChatResponse {
        let request = try makeChatCompletionRequest(body: body, apiKey: apiKey)
        let (data, response) = try await translationTransport.send(request)
        // `throwIfFailed` покрывает оба случая ровно одной проверкой: явный отказ HTTP (не 2xx)
        // и отказ в теле 200-го ответа (Pitfall 1) — decode ниже поэтому уже не встретит `error`.
        try throwIfFailed(data: data, response: response)
        return try decode(OpenRouterChatResponse.self, from: data, statusCode: response.statusCode)
    }

    // MARK: - Общая механика запроса

    private func makeGETRequest(path: String, apiKey: String?) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "GET"
        applyAttributionHeaders(to: &request, apiKey: apiKey)
        return request
    }

    private func makeChatCompletionRequest(body: OpenRouterChatRequest, apiKey: String) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("/chat/completions"))
        request.httpMethod = "POST"
        applyAttributionHeaders(to: &request, apiKey: apiKey)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    /// `HTTP-Referer`/`X-OpenRouter-Title` — атрибуция приложения в публичном рейтинге OpenRouter
    /// (research.md OQ4: решение «публично», `X-Title` — legacy без атрибуции, Pitfall 3).
    /// `Authorization` добавляется, только если ключ есть — `models(apiKey: nil)` вызывает
    /// `/models` без ключа вовсе (R6), заголовок в этом случае отправлять нечего и незачем.
    private func applyAttributionHeaders(to request: inout URLRequest, apiKey: String?) {
        request.setValue("https://kekoso.app", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("Kekoso", forHTTPHeaderField: "X-OpenRouter-Title")
        if let apiKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
    }

    /// Единственная проверка отказа для всех трёх ручек: статус вне `2xx`, **или** тело несёт
    /// `error` даже на `2xx` (Pitfall 1, AC8). Тело декодируется как обобщённый конверт
    /// `{"error": {...}}` — для сервисных ручек это единственная форма отказа, а для
    /// `/chat/completions` тот же конверт читает и `error` внутри `OpenRouterChatResponse`,
    /// потому что это одно и то же поле на проводе.
    private func throwIfFailed(data: Data, response: HTTPURLResponse) throws {
        let bodyError = try? JSONDecoder().decode(OpenRouterErrorEnvelope.self, from: data).error
        guard (200...299).contains(response.statusCode), bodyError == nil else {
            throw OpenRouterRequestError(
                statusCode: statusCode(forResponseStatusCode: response.statusCode, bodyError: bodyError),
                errorType: bodyError?.metadata?.errorType,
                hasBodyError: response.statusCode == 200 && bodyError != nil,
                retryAfter: retryAfter(from: response),
                hasRateLimitHeaders: response.value(forHTTPHeaderField: "X-RateLimit-Remaining") != nil
            )
        }
    }

    /// На 200-м статусе `error.code` из тела — единственный сигнал реального исхода (Pitfall 1,
    /// REV-28): генерация уже началась, и сам HTTP-код больше не отличает, например, отрицательный
    /// баланс (402) от перегруженного провайдера (503). На «настоящих» отказных статусах код
    /// ответа уже точен, тело в `code` дублирует то же значение — трогать нечего.
    private func statusCode(forResponseStatusCode responseStatusCode: Int, bodyError: OpenRouterErrorBody?) -> Int {
        guard responseStatusCode == 200 else { return responseStatusCode }
        return bodyError?.code ?? 200
    }

    private func retryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After") else {
            return nil
        }
        return TimeInterval(raw)
    }

    /// Декодирует тело успешного ответа; ошибку разбора (непонятная форма, HTML вместо JSON)
    /// сворачивает в тот же `OpenRouterRequestError`, что и явный отказ HTTP, а не даёт наружу
    /// утечь сырой `DecodingError` — вызывающая сторона обязана иметь дело с одним типом ошибки
    /// этого клиента, не с двумя.
    private func decode<T: Decodable>(_ type: T.Type, from data: Data, statusCode: Int) throws -> T {
        guard let value = try? JSONDecoder().decode(T.self, from: data) else {
            throw OpenRouterRequestError(
                statusCode: statusCode,
                errorType: nil,
                retryAfter: nil,
                hasRateLimitHeaders: false
            )
        }
        return value
    }
}

/// Конверт `{"data": [...]}` ответа `/models`/`/models/user` — тот же приём, что `TokenEnvelope`
/// в `LicenseAPI.swift`: разбор формы провода живёт рядом с клиентом, а не в файле DTO, потому
/// что это деталь конкретного HTTP-вызова, а не часть публичной формы `OpenRouterModel`.
private nonisolated struct OpenRouterModelListEnvelope: Decodable {
    let data: [OpenRouterModel]
}
