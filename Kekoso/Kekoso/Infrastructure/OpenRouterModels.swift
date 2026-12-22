//
//  OpenRouterModels.swift
//  Kekoso
//

import Foundation

// DTO контура OpenRouter — намеренно **нестрогие**: все поля, кроме тех, что реально нужны
// каждому запросу, `Optional`, а незнакомые ключи ответа просто отбрасываются `JSONDecoder`
// (никаких явных списков полей на выброс не нужно). OpenRouter меняет форму ответа без
// версионирования API (research.md, Dependency Passport — «adopt-with-caution»), и клиент не
// должен падать на поле, которого не ждал. Типы — верхнего уровня, не вложены друг в друга:
// вложенность глубже одного уровня запрещена линтером проекта (`nesting`), а этот файл и так
// сцепляет по два-три уровня формы ответа (`choices[].message.content`,
// `data.free_model_daily_requests.remaining`).

// MARK: - Запрос `POST /chat/completions`

/// Запрос на перевод или правку диктовки. По умолчанию рассуждения отключены.
/// Все запросы идут без стороннего хранения текста пользователя
/// (`data_collection: "deny"` — единственный сетевой контур с текстом пользователя в продукте
/// с обещанием «всё локально», research.md Decision Log), без потоковой выдачи (ответ разбирается
/// целиком постобработкой, не по токену). `max_tokens`, `stop`, `response_format`, `models[]` —
/// не поля структуры вовсе, а не пустые/false значения: отправить их вызывающий код физически
/// не может (Pitfall 2, 12, 14, 17).
nonisolated struct OpenRouterChatRequest: Encodable, Equatable {
    let model: String
    let messages: [OpenRouterChatMessage]
    let temperature: Double?
    let maxCompletionTokens: Int
    let reasoning: OpenRouterReasoningConfig
    let provider: OpenRouterProviderConfig
    let stream: Bool

    enum CodingKeys: String, CodingKey {
        case model, messages, temperature
        case maxCompletionTokens = "max_completion_tokens"
        case reasoning, provider, stream
    }

    init(model: String, messages: [OpenRouterChatMessage], temperature: Double?, maxCompletionTokens: Int,
         effort: String? = nil) {
        self.model = model
        self.messages = messages
        self.temperature = temperature
        self.maxCompletionTokens = maxCompletionTokens
        self.reasoning = OpenRouterReasoningConfig(enabled: effort == nil ? false : nil, exclude: true, effort: effort)
        self.provider = OpenRouterProviderConfig(dataCollection: "deny")
        self.stream = false
    }
}

/// Одно сообщение чата (`system`/`user`) — сборка списка сообщений (промпт + текст) живёт
/// в `TranslationLogic` (соседняя задача волны), этот тип только несёт форму провода.
nonisolated struct OpenRouterChatMessage: Encodable, Equatable {
    let role: String
    let content: String
}

/// `{"enabled": false, "exclude": true}` — выключает бюджет на рассуждения там, где модель их
/// поддерживает, и просит не возвращать блок рассуждений, если модель всё равно их считает.
nonisolated struct OpenRouterReasoningConfig: Encodable, Equatable {
    let enabled: Bool?
    let exclude: Bool
    var effort: String?
}

/// `{"data_collection": "deny"}` — используются только провайдеры, не хранящие данные нетранзитно
/// (Pitfall 10: это не то же самое, что `zdr`, который сузил бы выбор моделей до одной).
nonisolated struct OpenRouterProviderConfig: Encodable, Equatable {
    let dataCollection: String

    enum CodingKeys: String, CodingKey {
        case dataCollection = "data_collection"
    }
}

// MARK: - Ответ `POST /chat/completions`

/// Ответ `/chat/completions`. `error` — не гипотетическое поле: провайдер может отдать
/// заголовки 200 и только потом упасть, и тогда тело несёт только `id` и `error`, без `choices`
/// (Pitfall 1; подтверждено `docs/api_reference/errors-and-debugging`, «Non-streaming requests
/// send the status at the same point… you receive a `200 OK` whose JSON body holds only an
/// `error` object and no `choices`»). Клиент обязан читать это поле на любом статусе, не только
/// на явной ошибке HTTP.
nonisolated struct OpenRouterChatResponse: Decodable, Equatable {
    let id: String?
    let model: String?
    let choices: [OpenRouterChoice]?
    let usage: OpenRouterUsage?
    let error: OpenRouterErrorBody?
}

/// Один вариант ответа. `finishReason` собирается из `finish_reason`, а если его нет — из
/// `native_finish_reason` (сырой код провайдера, Pitfall 18): постобработке (`TranslationLogic`,
/// соседняя задача) всё равно, откуда пришло значение `length`/`max_tokens`/`max_output_tokens`,
/// а вот отсутствие обеих причин трактовать как обрезку было бы ошибкой.
nonisolated struct OpenRouterChoice: Decodable, Equatable {
    let message: OpenRouterChoiceMessage?
    let finishReason: String?

    private enum CodingKeys: String, CodingKey {
        case message
        case finishReason = "finish_reason"
        case nativeFinishReason = "native_finish_reason"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decodeIfPresent(OpenRouterChoiceMessage.self, forKey: .message)
        let finishReason = try container.decodeIfPresent(String.self, forKey: .finishReason)
        let nativeFinishReason = try container.decodeIfPresent(String.self, forKey: .nativeFinishReason)
        self.finishReason = finishReason ?? nativeFinishReason
    }
}

/// Текст ответа модели — `nil`, если модель отказалась генерировать вовсе (не то же самое,
/// что пустая строка после постобработки).
nonisolated struct OpenRouterChoiceMessage: Decodable, Equatable {
    let content: String?
}

/// Реальный `usage` несёт токены и `cost_details`, но перевод платит только за фактическую
/// стоимость запроса в кредитах (R20 — идёт в трассу истории); остальные поля здесь не нужны,
/// а нестрогое декодирование их и не потребует.
nonisolated struct OpenRouterUsage: Decodable, Equatable {
    let cost: Double?
}

// MARK: - Тело ошибки — общее для сервисных ручек и `/chat/completions`

/// Форма `error` одинакова что на 4xx/5xx сервисных ручек (`/key`, `/models`), что внутри 200-го
/// тела `/chat/completions` (Pitfall 1) — единственное отличие в том, в каком статусе она
/// приходит, не в форме. `code` — число (Chat Completions отдаёт `error.code` как `Int`, в
/// отличие от «плоского» skin'а `/responses`, который здесь не используется) и с REV-28 несёт
/// реальный исход даже на 200-м статусе — `URLSessionOpenRouterAPI.throwIfFailed` подставляет его
/// вместо кода ответа. `message` намеренно не декодируется вовсе (REV-29, тот же аргумент, что у
/// `OpenRouterRequestError` в `OpenRouterAPI.swift`): он может нести обратно текст пользователя
/// (Pitfall 20, `metadata.flagged_input`), а без единого потребителя декодированное поле — это
/// готовый случайный `String(describing:)` в лог.
nonisolated struct OpenRouterErrorBody: Decodable, Equatable {
    let code: Int?
    let metadata: OpenRouterErrorMetadata?
}

/// `error_type` — единственное стабильное поле для программного `switch` (research.md,
/// `errors-and-debugging`: «error_type is the stable field; the wire location differs per
/// skin»). Остальные ключи `metadata` (`flagged_input`, `patterns`, `provider_code`…) не
/// разбираются нарочно — `flagged_input` несёт текст пользователя и не должен даже временно
/// жить в типизированном поле, которое легко случайно залогировать (Pitfall 20).
nonisolated struct OpenRouterErrorMetadata: Decodable, Equatable {
    let errorType: String?

    enum CodingKeys: String, CodingKey {
        case errorType = "error_type"
    }
}

/// Конверт `{"error": {...}}` — форма отказа сервисных ручек `GET /key` и `GET /models`
/// (`UnauthorizedResponse`/`ForbiddenResponse`/… в `openapi.yaml`); у `/chat/completions` то же
/// поле уже включено прямо в `OpenRouterChatResponse.error`, но конверт декодируется тем же
/// декодером и там — `URLSessionOpenRouterAPI` проверяет присутствие `error` одним способом
/// для всех трёх ручек, а не дублирует разбор.
nonisolated struct OpenRouterErrorEnvelope: Decodable, Equatable {
    let error: OpenRouterErrorBody?
}

// MARK: - Ответ `GET /key`

/// Сведения о ключе (R2/R3) — плоский тип для вызывающей стороны, хотя провод несёт их под
/// `{"data": {...}}` (как и `/models`, весь публичный API OpenRouter оборачивает полезную
/// нагрузку в `data`; подтверждено `openapi.yaml`, схема `getCurrentKey`). Разворачивание
/// конверта — деталь декодирования этого типа, не забота клиента.
nonisolated struct OpenRouterKeyInfo: Decodable, Equatable {
    let isFreeTier: Bool?
    let limit: Double?
    let usage: Double?
    let freeModelDailyRequests: OpenRouterFreeModelDailyRequests?

    private enum CodingKeys: String, CodingKey {
        case data
    }

    private enum DataCodingKeys: String, CodingKey {
        case isFreeTier = "is_free_tier"
        case limit
        case usage
        case freeModelDailyRequests = "free_model_daily_requests"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let data = try container.nestedContainer(keyedBy: DataCodingKeys.self, forKey: .data)
        isFreeTier = try data.decodeIfPresent(Bool.self, forKey: .isFreeTier)
        limit = try data.decodeIfPresent(Double.self, forKey: .limit)
        usage = try data.decodeIfPresent(Double.self, forKey: .usage)
        freeModelDailyRequests = try data.decodeIfPresent(
            OpenRouterFreeModelDailyRequests.self,
            forKey: .freeModelDailyRequests
        )
    }
}

/// Суточная квота бесплатных моделей (R3) — `used` из ответа не нужен ни одному экрану,
/// поэтому не разбирается: нестрогое декодирование просто отбросит его.
nonisolated struct OpenRouterFreeModelDailyRequests: Decodable, Equatable {
    let remaining: Int?
    let limit: Int?
}

// MARK: - Ответ `GET /models` / `GET /models/user`

/// Одна модель каталога — **`Codable`**, а не только `Decodable`: кэш каталога (соседняя задача
/// волны) пишет список на диск между запусками и обязан уметь прочитать то, что сам записал.
/// `endpoints` из ответа не читается вовсе (Pitfall 7 — их наличие не доказывает живость модели,
/// а живая проверка не входит в объём этой задачи), поэтому в типе для него нет поля.
nonisolated struct OpenRouterModel: Codable, Equatable {
    let id: String
    let name: String
    let pricing: OpenRouterModelPricing?
    let supportedParameters: [String]?

    enum CodingKeys: String, CodingKey {
        case id, name, pricing
        case supportedParameters = "supported_parameters"
    }
}

/// Цена модели — строки, не числа: OpenRouter отдаёт `pricing.prompt`/`pricing.completion`
/// как строковые десятичные дроби (`"0.0000006"`), чтобы не терять точность в JSON `number`.
nonisolated struct OpenRouterModelPricing: Codable, Equatable {
    let prompt: String?
    let completion: String?
}
