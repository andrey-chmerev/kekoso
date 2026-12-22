//
//  MCPHelperRouting.swift
//  KekosoMCPKit
//

import Foundation

/// Что хелпер `kekoso-mcp` делает с одним уже классифицированным входящим сообщением
/// (`MCPDispatchLogic.classify`).
///
/// Отдельный тип, а не `if` внутри цикла чтения, по той же причине, по какой отдельно живёт
/// `MCPDispatchLogic.handshakeResponse`: цель `KekosoTests` не линкует таргет хелпера вовсе
/// (см. doc-комментарий `MCPConnectLogic`), и любое решение, оставленное в самом цикле,
/// оказывается вне досягаемости тестов. Здесь решение принимается, там — только исполняется.
///
/// Четыре случая, а не два. `reply` и `ignore` — очевидные; `forwardToApplication` отделён
/// потому, что это единственный маршрут, который поднимает приложение и потому обязан быть
/// узким и перечислимым; `replyWithoutID` существует, потому что у испорченной строки и
/// у батча идентификатора нет вовсе — а `MCPResponse.id` не опционален намеренно, чтобы
/// нельзя было собрать ответ без `id` там, где `id` есть.
public nonisolated enum MCPHelperRoute: Sendable, Hashable {
    /// Хелпер отвечает сам, приложение не поднимая: рукопожатие и `methodNotFound`.
    case reply(MCPResponse)

    /// Ответ с `id: null` — единственный случай, когда идентификатора нет вовсе.
    case replyWithoutID(MCPError)

    /// Доходит до работающего приложения: `tools/call` и `notifications/cancelled`.
    case forwardToApplication(MCPIncoming)

    /// Ответа не требуется: уведомления вне области хелпера и разделительная пустая строка.
    case ignore
}

public extension MCPDispatchLogic {

    /// Единственный метод, ради которого хелпер вообще идёт к приложению. Отдельной
    /// константой, а не строкой в теле `route`, чтобы тест сверялся с тем же значением,
    /// а не с его копией.
    static let applicationMethod = "tools/call"

    /// Единственное уведомление, которое обязано дойти до приложения: без него отменённая
    /// работа продолжалась бы там после того, как хелпер уже замолчал локально (REV-1).
    static let applicationNotification = "notifications/cancelled"

    /// Решает судьбу одного входящего сообщения.
    ///
    /// Всё, что не `tools/call`, уходит в `handshakeResponse` — включая незнакомые методы:
    /// тот отвечает на три метода рукопожатия и возвращает `methodNotFound` на остальное,
    /// то есть ровно то, что здесь и требуется. Дублировать список методов рукопожатия
    /// вторым набором строк значило бы завести вторую точку правды, которая разойдётся
    /// с первой в день, когда в рукопожатие добавится метод.
    static func route(_ incoming: MCPIncoming, youTubeAvailable: Bool) -> MCPHelperRoute {
        switch incoming {
        case .request(let request):
            guard request.method != applicationMethod else { return .forwardToApplication(incoming) }
            return .reply(handshakeResponse(for: request, youTubeAvailable: youTubeAvailable))

        case .notification(let notification):
            guard notification.method == applicationNotification else { return .ignore }
            return .forwardToApplication(incoming)

        case .batch:
            // Батч JSON-RPC убран из протокола в ревизии 2025-06-18 — той самой, которую
            // хелпер объявляет предпочтительной. Молчание было бы хуже отказа: клиент,
            // приславший батч, ждал бы массив ответов вечно.
            return .replyWithoutID(.invalidRequest("Batch requests are not supported"))

        case .malformed(let error):
            return .replyWithoutID(error)

        case .empty:
            return .ignore
        }
    }

    /// Кадр ответа с `id: null` — форма, предписанная JSON-RPC 2.0 для ошибок, случившихся
    /// до того, как идентификатор запроса удалось прочитать.
    ///
    /// Возвращает `MCPValue`, а не `MCPResponse`, сознательно: `MCPResponse.id` не опционален,
    /// и делать его опциональным ради этого одного случая значило бы разрешить собрать ответ
    /// без `id` и на обычный запрос, где `id` обязан быть.
    static func frameWithoutID(_ error: MCPError) -> MCPValue {
        let encoded = (try? MCPValue.encoder.encode(error))
            .flatMap { try? MCPValue.decoder.decode(MCPValue.self, from: $0) }
        return .object([
            "jsonrpc": .string("2.0"),
            "id": .null,
            "error": encoded ?? .object([:])
        ])
    }

    /// Имя и версия агента из `initialize` — уходят в `MCPWireRequest.clientInfo` и дальше
    /// в журнал вызовов, где человек по ним и узнаёт, кто его о чём просил.
    ///
    /// `nil`, если клиент поля не прислал: `clientInfo` в `initialize` спецификацией
    /// предписан, но хелпер не вправе из-за его отсутствия отказать в рукопожатии — вызывающий
    /// подставит вместо него честную заглушку, а не выдуманное имя.
    static func clientInfo(fromInitialize request: MCPRequest) -> MCPClientInfo? {
        guard let info = request.params?["clientInfo"], let name = info["name"]?.string else {
            return nil
        }
        return MCPClientInfo(name: name, version: info["version"]?.string)
    }
}
