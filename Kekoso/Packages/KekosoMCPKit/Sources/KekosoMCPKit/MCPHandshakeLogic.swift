//
//  MCPHandshakeLogic.swift
//  KekosoMCPKit
//

import Foundation

/// Чистая логика рукопожатия MCP — `initialize`, `tools/list`, `server/discover` — и то, что
/// происходит на любом другом методе (`-32601`) или на уведомлении (ничего, JSON-RPC не
/// отвечает на них). Хелпер `kekoso-mcp` (`Kekoso/KekosoMCP/MCPHandshake.swift`) прогоняет эту
/// логику через настоящие stdin/stdout, ничего не решая сам — весь смысл вынести рукопожатие
/// сюда в том, чтобы оно отвечало **без обращения к приложению** (AC2): холодный старт Kekoso
/// с загрузкой модели Parakeet никогда не уложится в 10-секундный `startup_timeout_sec` Codex,
/// а статический каталог инструментов отвечает за микросекунды. Приложение хелпер поднимает
/// позже, у первого реального `tools/call` — там лимит другой: у stdio-серверов Claude Code
/// нет таймаута на отдельный запрос вовсе, только 30-минутный простой сессии целиком.
///
/// Область ответственности этого файла — ровно рукопожатие. Любой метод за его пределами
/// (в первую очередь `tools/call`, который обязан дойти до приложения) сегодня получает
/// `methodNotFound` только потому, что мост к приложению ещё не подключён к этому же циклу
/// чтения, а не потому, что `tools/call` признан несуществующим методом протокола.
public extension MCPDispatchLogic {

    /// Единственная точка входа хелпера: решает, что ответить (если вообще отвечать) на уже
    /// классифицированное входящее сообщение (`MCPDispatchLogic.classify`).
    ///
    /// Уведомление, батч, испорченная строка и разделительная пустая строка дают `nil` здесь —
    /// не потому, что ответ им не положен по спецификации вообще (батч и испорченный JSON
    /// в общем случае — забота более широкого диспетчера, которого эта задача не строит),
    /// а потому, что рукопожатие ими не занимается: `notifications/initialized` — единственная
    /// нотификация в его области, и `nil` для неё — правильный ответ (JSON-RPC не отвечает
    /// на уведомления).
    static func handshakeResponse(for incoming: MCPIncoming, youTubeAvailable: Bool) -> MCPResponse? {
        guard case .request(let request) = incoming else { return nil }
        return handshakeResponse(for: request, youTubeAvailable: youTubeAvailable)
    }

    /// Ответ на один запрос рукопожатия — раздельно от `MCPIncoming`, чтобы тест мог проверить
    /// каждый метод напрямую, без промежуточного разбора строки.
    static func handshakeResponse(for request: MCPRequest, youTubeAvailable: Bool) -> MCPResponse {
        switch request.method {
        case "initialize":
            return .result(id: request.id, initializeResult(request: request))
        case "tools/list":
            return .result(id: request.id, toolsListResult(youTubeAvailable: youTubeAvailable))
        default:
            // Для классического stdio -32601 на server/discover переводит Codex к initialize.
            return .failure(id: request.id, .methodNotFound("Method not found: \(request.method)"))
        }
    }
}

// MARK: - Тела ответов

private extension MCPDispatchLogic {
    static func initializeResult(request: MCPRequest) -> MCPValue {
        let requestedRevision = request.params?["protocolVersion"]?.string ?? ""
        return .object([
            "protocolVersion": .string(negotiate(requested: requestedRevision)),
            // `listChanged: false` — не заглушка, а честный факт: каталог этого процесса
            // зафиксирован на старте (доступность YouTube решена сборкой, см.
            // `MCPHandshake.youTubeAvailable`) и не меняется до его завершения.
            "capabilities": .object(["tools": .object(["listChanged": false])]),
            "serverInfo": .object([
                "name": "kekoso-mcp",
                // Версия реализации протокола — не MARKETING_VERSION приложения: цель типа
                // `com.apple.product-type.tool` не генерирует Info.plist и такого поля не
                // имеет. `wireProtocolVersion` уже существует как общая точка правды между
                // хелпером и приложением (см. doc-комментарий `KekosoMCPKit.swift`) — заводить
                // вторую константу версии ради этого одного поля незачем.
                "version": .string(String(KekosoMCPKit.wireProtocolVersion))
            ])
        ])
    }

    static func toolsListResult(youTubeAvailable: Bool) -> MCPValue {
        .object(["tools": toolsValue(youTubeAvailable: youTubeAvailable)])
    }

    /// Кодирует каталог инструментов в `MCPValue` через `Codable` самого `MCPTool`, а не
    /// собирает JSON-Schema второй раз вручную — единственный источник формы схемы уже
    /// `MCPTool.encode(to:)`/`MCPSchema.encode(to:)`.
    static func toolsValue(youTubeAvailable: Bool) -> MCPValue {
        let tools = MCPToolCatalogue.tools(youTubeAvailable: youTubeAvailable)
        guard let data = try? MCPValue.encoder.encode(tools),
              let value = try? MCPValue.decoder.decode(MCPValue.self, from: data) else {
            return .array([])
        }
        return value
    }
}
