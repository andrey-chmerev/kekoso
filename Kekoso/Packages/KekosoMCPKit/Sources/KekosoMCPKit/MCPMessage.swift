//
//  MCPMessage.swift
//  KekosoMCPKit
//

/// Идентификатор запроса JSON-RPC 2.0 — строка **или** число, потому что сама спецификация
/// разрешает оба вида, и реальные клиенты пользуются обоими вперемешку в одном соединении
/// (часть шлёт целые счётчики, часть — строки-UUID). Своего типа без разбора на вид не хватило
/// бы: `"1"` и `1` — разные идентификаторы для клиента, и ответ обязан вернуть тот же вид,
/// каким пришёл запрос, иначе клиент не сопоставит ответ со своим ожиданием.
public nonisolated enum MCPRequestID: Sendable, Hashable {
    case string(String)
    case number(Int)
}

// MARK: - Литералы

extension MCPRequestID: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(value) }
}

// MARK: - Codable

extension MCPRequestID: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        // Число разбираем раньше строки: `1` без кавычек в JSON обязан остаться числом,
        // а не совпасть со строковым `"1"`, который тот же сервер мог прислать другому клиенту.
        if let value = try? container.decode(Int.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Идентификатор запроса не является ни строкой, ни числом"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        }
    }
}

// MARK: - Запрос

/// Запрос JSON-RPC 2.0, ожидающий ответа. От `MCPNotification` отличается ровно наличием
/// `id` — и оба типа существуют раздельно, а не как один тип с опциональным `id`, потому
/// что тогда каждое место, которое получает сообщение (диспетчер вызовов, тесты), заново
/// проверяло бы рукой, что за сообщение перед ним, вместо того чтобы это решал выбор типа.
public nonisolated struct MCPRequest: Sendable, Hashable {
    public let id: MCPRequestID
    public let method: String
    public let params: MCPValue?

    public init(id: MCPRequestID, method: String, params: MCPValue? = nil) {
        self.id = id
        self.method = method
        self.params = params
    }
}

extension MCPRequest: Codable {
    private enum CodingKeys: String, CodingKey {
        case jsonrpc, id, method, params
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Версию провода не сохраняем в типе: он сам всегда пишет "2.0" при кодировании,
        // а хранить прочитанное значение было бы дублированием той же гарантии.
        _ = try container.decodeIfPresent(String.self, forKey: .jsonrpc)
        id = try container.decode(MCPRequestID.self, forKey: .id)
        method = try container.decode(String.self, forKey: .method)
        // `decodeIfPresent` не годится здесь: он трактует явный `params: null` так же,
        // как отсутствие ключа, а `MCPValue.null` — законное значение, которое обязано дойти.
        params = container.contains(.params) ? try container.decode(MCPValue.self, forKey: .params) : nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("2.0", forKey: .jsonrpc)
        try container.encode(id, forKey: .id)
        try container.encode(method, forKey: .method)
        if let params { try container.encode(params, forKey: .params) }
    }
}

// MARK: - Уведомление

/// Уведомление JSON-RPC 2.0 — сообщение, не ждущее ответа. У него нет `id` не только по
/// значению, но и по форме: поле `id` не должно попасть в JSON вовсе, потому что именно
/// наличием этого поля получатель отличает запрос (обязан ответить) от уведомления
/// (отвечать не на что) — `id: null` тут не заменитель отсутствия поля, а другое сообщение.
public nonisolated struct MCPNotification: Sendable, Hashable {
    public let method: String
    public let params: MCPValue?

    public init(method: String, params: MCPValue? = nil) {
        self.method = method
        self.params = params
    }
}

extension MCPNotification: Codable {
    private enum CodingKeys: String, CodingKey {
        case jsonrpc, method, params
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        _ = try container.decodeIfPresent(String.self, forKey: .jsonrpc)
        method = try container.decode(String.self, forKey: .method)
        params = container.contains(.params) ? try container.decode(MCPValue.self, forKey: .params) : nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("2.0", forKey: .jsonrpc)
        try container.encode(method, forKey: .method)
        if let params { try container.encode(params, forKey: .params) }
    }
}

// MARK: - Ответ

/// Ответ JSON-RPC 2.0. `result` и `error` собраны в один `Outcome`, а не в два независимых
/// `Optional`-поля, потому что спецификация требует ровно одно из двух — раздельные поля
/// допустили бы в рантайме состояние «оба сразу» или «ни одного», которое пришлось бы потом
/// объяснять через `precondition` вместо того, чтобы компилятор исключил его самим типом.
public nonisolated struct MCPResponse: Sendable, Hashable {
    public enum Outcome: Sendable, Hashable {
        case result(MCPValue)
        case error(MCPError)
    }

    public let id: MCPRequestID
    public let outcome: Outcome

    public init(id: MCPRequestID, outcome: Outcome) {
        self.id = id
        self.outcome = outcome
    }

    public static func result(id: MCPRequestID, _ value: MCPValue) -> MCPResponse {
        MCPResponse(id: id, outcome: .result(value))
    }

    public static func failure(id: MCPRequestID, _ error: MCPError) -> MCPResponse {
        MCPResponse(id: id, outcome: .error(error))
    }
}

extension MCPResponse: Codable {
    private enum CodingKeys: String, CodingKey {
        case jsonrpc, id, result, error
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        _ = try container.decodeIfPresent(String.self, forKey: .jsonrpc)
        id = try container.decode(MCPRequestID.self, forKey: .id)
        let hasResult = container.contains(.result)
        let hasError = container.contains(.error)
        switch (hasResult, hasError) {
        case (true, false):
            outcome = .result(try container.decode(MCPValue.self, forKey: .result))
        case (false, true):
            outcome = .error(try container.decode(MCPError.self, forKey: .error))
        default:
            // Оба поля сразу или ни одного — не валидный ответ по спецификации; молча
            // выбрать одно из двух означало бы скрыть от вызывающего испорченное сообщение,
            // которое он иначе мог бы диагностировать сам.
            throw DecodingError.dataCorruptedError(
                forKey: .result,
                in: container,
                debugDescription: "Ответ обязан нести либо result, либо error, но не оба и не ни одного"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("2.0", forKey: .jsonrpc)
        try container.encode(id, forKey: .id)
        switch outcome {
        case .result(let value): try container.encode(value, forKey: .result)
        case .error(let mcpError): try container.encode(mcpError, forKey: .error)
        }
    }
}
