//
//  MCPHelperRoutingTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// Маршрутизация одного входящего сообщения внутри хелпера: что он отвечает сам, что несёт
/// приложению, что игнорирует молча.
///
/// Почему это отдельная проверяемая логика, а не `if` внутри цикла чтения хелпера: цель
/// `KekosoTests` не линкует таргет `KekosoMCP` вовсе, и всё, что оставлено там, не видит
/// ни один тест. Ровно так и пропала сборка процесса — части хелпера были написаны и покрыты
/// тестами порознь, а соединить их в работающий процесс не поручили никому, и обнаружилось
/// это только живым запуском бинарника (см. `MCPHelperProcessTests`).
@Suite("MCPHelperRouting — куда уходит каждое входящее сообщение")
struct MCPHelperRoutingTests {

    private static func route(_ line: String) -> MCPHelperRoute {
        MCPDispatchLogic.route(MCPDispatchLogic.classify(line), youTubeAvailable: true)
    }

    @Test("tools/call — единственный запрос, который уходит приложению")
    func toolsCallGoesToApplication() {
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"vocabulary_list"}}"#
        guard case .forwardToApplication(let incoming) = Self.route(line) else {
            Issue.record("tools/call обязан уходить приложению")
            return
        }
        guard case .request(let request) = incoming else {
            Issue.record("до приложения обязан дойти сам запрос, а не что-то иное")
            return
        }
        #expect(request.method == "tools/call")
    }

    @Test("рукопожатие хелпер отвечает сам, приложение не поднимая",
          arguments: ["initialize", "tools/list"])
    func handshakeAnsweredLocally(method: String) {
        let line = #"{"jsonrpc":"2.0","id":7,"method":"\#(method)"}"#
        guard case .reply(let response) = Self.route(line) else {
            Issue.record("\(method) обязан отвечаться на месте")
            return
        }
        #expect(response.id == .number(7))
        guard case .result = response.outcome else {
            Issue.record("\(method) обязан отвечать результатом, а не ошибкой")
            return
        }
    }

    @Test("Неподдерживаемые запросы получают methodNotFound без запуска приложения",
          arguments: ["server/discover", "resources/list"])
    func unknownMethodAnsweredLocally(method: String) {
        guard case .reply(let response) = Self.route(#"{"jsonrpc":"2.0","id":3,"method":"\#(method)"}"#),
              case .error(let error) = response.outcome else {
            Issue.record("незнакомый метод обязан получить ошибку")
            return
        }
        #expect(error.code == MCPError.methodNotFoundCode)
    }

    @Test("notifications/cancelled уходит приложению — иначе работа там не остановится")
    func cancellationGoesToApplication() {
        let line = #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#
        guard case .forwardToApplication = Self.route(line) else {
            Issue.record("отмена обязана доходить до приложения")
            return
        }
    }

    @Test("notifications/initialized не требует ни ответа, ни приложения")
    func initializedNotificationIgnored() {
        #expect(Self.route(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == .ignore)
    }

    @Test("пустая строка-разделитель — не сообщение")
    func emptyLineIgnored() {
        #expect(Self.route("   ") == .ignore)
    }

    @Test("испорченный JSON получает ответ без id, а не молчание")
    func malformedAnsweredWithoutID() {
        guard case .replyWithoutID(let error) = Self.route("{не json") else {
            Issue.record("испорченная строка обязана получить ответ")
            return
        }
        #expect(error.code == MCPError.parseErrorCode)
    }

    @Test("батч отклоняется явно — в ревизии 2025-06-18 его нет")
    func batchRejected() {
        guard case .replyWithoutID(let error) = Self.route(#"[{"jsonrpc":"2.0","id":1,"method":"tools/list"}]"#) else {
            Issue.record("батч обязан получить отказ, а не молчание")
            return
        }
        #expect(error.code == MCPError.invalidRequestCode)
    }

    @Test("кадр без id — валидный JSON-RPC с id: null")
    func frameWithoutIDShape() {
        let frame = MCPDispatchLogic.frameWithoutID(.parseError())
        #expect(frame["jsonrpc"]?.string == "2.0")
        #expect(frame["id"] == .null)
        #expect(frame["error"]?["code"]?.int == MCPError.parseErrorCode)
    }

    // MARK: - clientInfo

    @Test("имя агента берётся из initialize — оно попадает в журнал вызовов")
    func clientInfoRead() {
        let params = MCPValue.object(["clientInfo": .object([
            "name": .string("Claude Code"), "version": .string("2.1")
        ])])
        let info = MCPDispatchLogic.clientInfo(fromInitialize: MCPRequest(id: 1, method: "initialize", params: params))
        #expect(info?.name == "Claude Code")
        #expect(info?.version == "2.1")
    }

    @Test("клиент без clientInfo не выдумывается — nil, а не пустое имя")
    func clientInfoAbsent() {
        let request = MCPRequest(id: 1, method: "initialize", params: .object([:]))
        #expect(MCPDispatchLogic.clientInfo(fromInitialize: request) == nil)
    }
}
