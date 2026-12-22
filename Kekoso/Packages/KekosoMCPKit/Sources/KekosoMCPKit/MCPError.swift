//
//  MCPError.swift
//  KekosoMCPKit
//

/// Ошибка JSON-RPC 2.0 — ровно в том виде, в котором её ждёт клиент на другом конце провода.
///
/// Код и сообщение — не диагностика для разработчика, а часть контракта: MCP-клиенты
/// различают отказы по `code` и часто показывают `message` пользователю как есть, не заглядывая
/// в `data`. Стандартные коды раздела 5.1 спецификации вынесены статикой ниже, а не отдельным
/// `enum` с `rawValue`, потому что `code` в самом сообщении — просто `Int` по формату провода,
/// и заворачивать его в тип пришлось бы разворачивать обратно на каждой границе — при кодировании
/// и при сравнении с ответом чужого сервера, который своего типа знать не может.
public nonisolated struct MCPError: Sendable, Hashable, Codable, Error {
    public let code: Int
    public let message: String
    public let data: MCPValue?

    public init(code: Int, message: String, data: MCPValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

// MARK: - Стандартные коды

public extension MCPError {
    /// Коды из раздела 5.1 спецификации JSON-RPC 2.0 — общие для всех реализаций протокола,
    /// а не придуманные нами: клиент, который никогда не видел kekoso-mcp, обязан узнать
    /// «нет такого метода» по одному числу без документации конкретного сервера.
    static let parseErrorCode = -32700
    static let invalidRequestCode = -32600
    static let methodNotFoundCode = -32601
    static let invalidParamsCode = -32602
    static let internalErrorCode = -32603

    /// Сообщение по умолчанию берётся из текста спецификации: диспетчер вызовов почти
    /// всегда знает код раньше, чем повод, и подстановка своего текста здесь была бы
    /// лишней обязанностью на каждом месте вызова.
    static func parseError(_ message: String = "Parse error", data: MCPValue? = nil) -> MCPError {
        MCPError(code: parseErrorCode, message: message, data: data)
    }

    static func invalidRequest(_ message: String = "Invalid Request", data: MCPValue? = nil) -> MCPError {
        MCPError(code: invalidRequestCode, message: message, data: data)
    }

    static func methodNotFound(_ message: String = "Method not found", data: MCPValue? = nil) -> MCPError {
        MCPError(code: methodNotFoundCode, message: message, data: data)
    }

    static func invalidParams(_ message: String = "Invalid params", data: MCPValue? = nil) -> MCPError {
        MCPError(code: invalidParamsCode, message: message, data: data)
    }

    static func internalError(_ message: String = "Internal error", data: MCPValue? = nil) -> MCPError {
        MCPError(code: internalErrorCode, message: message, data: data)
    }
}
