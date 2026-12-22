//
//  MCPServerLoop.swift
//  KekosoMCP
//

import Foundation
import KekosoMCPKit

/// Сам процесс `kekoso-mcp`: один цикл чтения stdin, из которого расходятся оба маршрута —
/// рукопожатие, на которое хелпер отвечает сам, и `tools/call`, ради которого он поднимает
/// приложение.
///
/// **Цикл ровно один.** `MCPStdio.standardInputLines()` заводит поток-читатель и забирает
/// байты из общего дескриптора; два таких цикла разделили бы входной поток между собой
/// случайным образом, и часть запросов молча пропала бы. Поэтому здесь единственное место
/// в процессе, где вызывается `standardInputLines`, и всё, что должно происходить с
/// входящими сообщениями, происходит внутри этого цикла.
///
/// **Решение — не здесь.** Куда отправить сообщение, решает `MCPDispatchLogic.route`
/// в `KekosoMCPKit`, где это проверяет тест: цель `KekosoTests` не линкует таргет хелпера
/// вовсе, и логика, оставленная в этом файле, была бы логикой, которую никто не проверяет.
/// Здесь — только исполнение решения.
///
/// **Цикл обязан оставаться отзывчивым.** `MCPCallProxy.handle` для `tools/call` заводит
/// отдельный `Task` и возвращает управление сразу, не дожидаясь конца распознавания. Иначе
/// `notifications/cancelled`, приходящее по тому же stdin во время долгого вызова, попало бы
/// в обработку только после его завершения — то есть отмена не работала бы вовсе.
enum MCPServerLoop {

    /// Имя агента, пока он не представился в `initialize`. Честная заглушка, а не выдуманное
    /// имя: она попадает в журнал вызовов, который человек читает, чтобы понять, кто его о чём
    /// просил, и «unknown» там — правда, а «Claude Code» — догадка.
    static let unknownClientName = "unknown client"

    /// Работает, пока клиент держит stdin открытым. Закрытие stdin — штатное завершение
    /// сессии MCP, а не ошибка: незавершённые вызовы в этот момент теряют смысл вместе с тем,
    /// кому они предназначались.
    static func run() async {
        let proxy = makeProxy()
        var clientInfo = MCPClientInfo(name: unknownClientName)

        for await line in MCPStdio.standardInputLines() {
            let incoming = MCPDispatchLogic.classify(line)

            if case .request(let request) = incoming,
               request.method == "initialize",
               let announced = MCPDispatchLogic.clientInfo(fromInitialize: request) {
                clientInfo = announced
            }

            switch MCPDispatchLogic.route(incoming, youTubeAvailable: MCPHandshake.youTubeAvailable) {
            case .reply(let response):
                await MCPStdio.writeFrame(response)
            case .replyWithoutID(let error):
                await MCPStdio.writeFrame(MCPDispatchLogic.frameWithoutID(error))
            case .forwardToApplication(let forwarded):
                await forward(forwarded, to: proxy, clientInfo: clientInfo)
            case .ignore:
                break
            }
        }
    }
}

// MARK: - Мост к приложению

private extension MCPServerLoop {

    /// Клиент сокета строится один раз на процесс и **до** первого сообщения, хотя соединение
    /// открывает только при вызове: его инициализатор проверяет длину пути сокета, и узнать
    /// об отказе лучше сразу, чем на середине первого `tools/call`.
    ///
    /// Отказ здесь не мешает рукопожатию: `Result` хранится, а не бросается, потому что хелпер
    /// с недоступным сокетом обязан всё равно представиться клиенту и показать каталог
    /// инструментов — иначе агент увидит вместо объяснимой ошибки мёртвый сервер.
    static func makeProxy() -> Result<MCPCallProxy, any Error> {
        Result { MCPCallProxy(socketClient: try MCPSocketClient()) }
    }

    static func forward(
        _ incoming: MCPIncoming,
        to proxy: Result<MCPCallProxy, any Error>,
        clientInfo: MCPClientInfo
    ) async {
        switch proxy {
        case .success(let proxy):
            await proxy.handle(incoming, clientInfo: clientInfo)

        case .failure(let error):
            // На уведомление об отмене ответа не бывает по JSON-RPC — а отменять при
            // неработающем мосте всё равно нечего: до приложения ни один вызов не дошёл.
            guard case .request(let request) = incoming else { return }
            await MCPStdio.writeFrame(MCPResponse.failure(
                id: request.id, .internalError(error.localizedDescription)
            ))
        }
    }
}
