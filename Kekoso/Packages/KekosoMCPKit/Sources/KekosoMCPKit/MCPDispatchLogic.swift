//
//  MCPDispatchLogic.swift
//  KekosoMCPKit
//

import Foundation

/// Итог разбора одной входящей строки stdio-транспорта — до какого бы то ни было исполнения.
///
/// Четыре случая, а не два (`request`/`notification`), потому что разбор обязан различить ещё
/// две ситуации, которые исполняются иначе, чем оба сообщения: батч приходит одной строкой,
/// но несёт внутри несколько независимых сообщений, а разделительная пустая строка не несёт
/// сообщения вовсе. Слить их с `malformed` значило бы заставить вызывающего заново отличать
/// «клиент ошибся» от «клиент прислал разделитель» после того, как разбор это уже знал.
public nonisolated enum MCPIncoming: Sendable, Hashable {
    case request(MCPRequest)
    case notification(MCPNotification)
    case batch([MCPValue])
    case malformed(MCPError)
    case empty
}

public extension MCPDispatchLogic {
    /// Разбирает одну строку stdio-транспорта в то, что с ней делать дальше.
    ///
    /// Различение запроса и уведомления идёт по наличию ключа `id`, а не по имени метода:
    /// так требует буква JSON-RPC 2.0 (`id` определяет, ждут ли ответа), и клиент, приславший
    /// произвольный метод без `id`, вправе не получить ответа — отвечать в этом случае значило
    /// бы нарушить контракт с его стороны.
    ///
    /// Испорченный JSON превращается в `.malformed`, а не в брошенное исключение: сервер обязан
    /// вернуть клиенту JSON-RPC-ошибку с кодом `-32700` и продолжить работу, а не упасть на первой
    /// же кривой строке — стабильность транспорта важнее строгости разбора.
    static func classify(_ line: String) -> MCPIncoming {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }

        guard let data = trimmed.data(using: .utf8),
              let value = try? MCPValue.decoder.decode(MCPValue.self, from: data) else {
            return .malformed(.parseError())
        }

        switch value {
        case .array(let elements):
            return .batch(elements)
        case .object(let fields):
            return classifyObject(fields, data: data)
        default:
            // Валидный JSON, но не объект и не массив (число, строка, bool, null сами по себе) —
            // не может быть ни запросом, ни уведомлением, ни батчем ни при какой форме сообщения.
            return .malformed(.invalidRequest())
        }
    }

    /// Наличие `id` решает исход, а не имя метода — см. doc-комментарий `classify`.
    private static func classifyObject(_ fields: [String: MCPValue], data: Data) -> MCPIncoming {
        do {
            if fields["id"] != nil {
                return .request(try MCPValue.decoder.decode(MCPRequest.self, from: data))
            }
            return .notification(try MCPValue.decoder.decode(MCPNotification.self, from: data))
        } catch {
            return .malformed(.invalidRequest())
        }
    }
}
