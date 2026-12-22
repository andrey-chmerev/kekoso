//
//  MCPCallProxy.swift
//  KekosoMCP
//

import Foundation
import KekosoMCPKit

/// Обвязка `tools/call` поверх настоящего stdin/stdout и сокета к приложению — рукопожатие
/// (`initialize`/`tools/list`/`server/discover`) эту область не обслуживает вовсе (см.
/// doc-комментарий `MCPHandshake`), и `tools/call` с `notifications/cancelled` — ровно то, что
/// остаётся хелперу на том же цикле чтения stdin.
///
/// Вся логика решения — «слать ли прогресс», «слать ли ещё финальный ответ» — в
/// `KekosoMCPKit.MCPCancellationRegistry`, чистой и проверенной тестом без единого потока или
/// сокета. Этот файл — только провод: разбирает `_meta.progressToken` запроса, строит
/// `MCPWireRequest` и шлёт его через `MCPSocketClient`, держит реестр `requestId → Task` для
/// кооперативной отмены, переводит `MCPWireProgress` в `notifications/progress` и пишет обе
/// стороны JSON-RPC (ответ и уведомление) в stdout через `MCPStdio.stdout`.
///
/// **Провод и внешний `id` — два разных идентификатора (REV-23).** `canonicalKey(for:)` строит
/// из внешнего JSON-RPC `id` только локальный ключ для `tasks` (Task, ждущий этот конкретный
/// вызов внутри этого актора) — на провод он больше не попадает. Идентификатор, что уходит в
/// `MCPWireRequest.requestID` и приходит обратно в `MCPWireProgress.requestID`, генерирует сам
/// `MCPCancellationRegistry.register(externalID:progressToken:)` — непредсказуемый `UUID`,
/// известный только этому экземпляру хелпера. Без этого разделения внешний `id`, который клиент
/// выбирает сам и почти всегда начинает с малых последовательных чисел, стал бы транспортным
/// идентификатором, общим для всех клиентов сразу подключённого сервера — и кадром отмены со
/// своим `id = 1` один агент мог бы отменить чужой вызов с тем же `id`. Подробности и почему это
/// безопасно — в doc-комментарии `MCPCancellationRegistry`.
///
/// **Прогресс не продлевает wall-clock таймаут клиента (Pitfall 9).** `notifications/progress`
/// сбрасывает *idle*-таймер клиента (у Claude Code это 30 минут простоя сессии), но не отменяет
/// и не отодвигает `timeout` из конфига конкретного MCP-сервера, если агент его выставил, —
/// это два независимых предела, и держатель одного не подменяет собой другой. Регулярный
/// прогресс достаточен для AC4 (idle-таймаут), но не является заменой достаточно большого
/// `timeout` там, где клиент его вообще применяет.
///
/// **Отмена — кооперативная, не мгновенная.** `Task.cancel()` не прерывает `read(2)`/`write(2)`
/// внутри `MCPSocketClient.send`, которые не являются точками проверки отмены. Что гарантирован
/// молчание сразу — это дальнейшие сообщения по этому `requestID`: `MCPCancellationRegistry`
/// отмечает вызов отменённым синхронно, и оба места, что решают, слать ли что-то дальше
/// (`forward(_:)`, ответ в `performCall`), проверяют это состояние заново перед каждой отправкой.
public actor MCPCallProxy {
    private let socketClient: MCPSocketClient
    private var registry = MCPCancellationRegistry()
    private var tasks: [String: Task<Void, Never>] = [:]

    public init(socketClient: MCPSocketClient) {
        self.socketClient = socketClient
    }

    /// Точка входа хелпера для одного уже классифицированного входящего сообщения
    /// (`MCPDispatchLogic.classify`). Обрабатывает только `tools/call` и `notifications/cancelled`
    /// — любой другой метод не её область (рукопожатие уже ответило на него раньше в том же
    /// цикле, либо это `methodNotFound`, за который отвечает диспетчер, а не этот тип).
    public func handle(_ incoming: MCPIncoming, clientInfo: MCPClientInfo) async {
        switch incoming {
        case .request(let request) where request.method == "tools/call":
            await startCall(request, clientInfo: clientInfo)
        case .notification(let notification) where notification.method == "notifications/cancelled":
            await handleCancellation(notification)
        default:
            break
        }
    }

    /// Вызывается, когда `MCPSocketClient.send(_:progress:)` доставил кадр `MCPWireProgress`
    /// мидфлайт — до финального ответа на этот же вызов (см. `performCall(...)`, который
    /// передаёт сюда каждый такой кадр через колбэк `progress:`).
    public func forward(_ progress: MCPWireProgress) async {
        guard let notification = registry.progressNotification(
            requestID: progress.requestID, fraction: progress.fraction, message: progress.message
        ) else { return }
        await sendNotification(notification)
    }
}

// MARK: - tools/call

private extension MCPCallProxy {
    func startCall(_ request: MCPRequest, clientInfo: MCPClientInfo) async {
        guard let params = request.params, let toolName = params["name"]?.string else {
            await sendResponse(.failure(id: request.id, .invalidParams("tools/call requires params.name")))
            return
        }
        let arguments = params["arguments"] ?? .object([:])
        let progressToken = params["_meta"]?["progressToken"]
        let externalKey = Self.canonicalKey(for: request.id)

        // `wireID` — свежий UUID этого вызова, не внешний `id` (REV-23): см. doc-комментарий
        // типа и `MCPCancellationRegistry.register(externalID:progressToken:)`.
        let wireID = registry.register(externalID: externalKey, progressToken: progressToken)
        let identity = CallIdentity(requestID: request.id, wireID: wireID, externalKey: externalKey)

        tasks[externalKey] = Task { [weak self] in
            await self?.performCall(identity, toolName: toolName, arguments: arguments, clientInfo: clientInfo)
        }
    }

    /// Три идентификатора одного и того же вызова, сгруппированные вместе только чтобы не
    /// разрастить сигнатуру `performCall` до отдельного параметра на каждый (REV-23 развёл их на
    /// разные значения — см. doc-комментарий типа): `requestID` уходит клиенту в ответе,
    /// `wireID` — приложению по проводу, `externalKey` — локальный ключ `tasks`/реестра.
    struct CallIdentity {
        let requestID: MCPRequestID
        let wireID: String
        let externalKey: String
    }

    func performCall(
        _ identity: CallIdentity, toolName: String, arguments: MCPValue, clientInfo: MCPClientInfo
    ) async {
        defer {
            tasks.removeValue(forKey: identity.externalKey)
            registry.finish(requestID: identity.wireID)
        }

        let wireRequest = MCPWireRequest(
            clientInfo: clientInfo, tool: toolName, arguments: arguments, requestID: identity.wireID
        )

        do {
            // `MCPSocketClient` зовёт этот колбэк с собственного выделенного потока обмена, не
            // с этого актора — `Task { await self?.forward(...) }` мостит каждый кадр обратно
            // на актор, тем же приёмом, каким сам `MCPSocketClient` мостит блокирующие сокеты
            // в async/await (`runBlocking`).
            let response = try await socketClient.send(wireRequest) { [weak self] progress in
                Task { await self?.forward(progress) }
            }
            guard !Task.isCancelled, registry.shouldSendResponse(requestID: identity.wireID) else { return }
            await sendResponse(Self.jsonRPCResponse(id: identity.requestID, wireOutcome: response.outcome))
        } catch {
            guard !Task.isCancelled, registry.shouldSendResponse(requestID: identity.wireID) else { return }
            await sendResponse(.failure(id: identity.requestID, .internalError(error.localizedDescription)))
        }
    }

    /// `.result` уже несёт содержимое, которое приложение собрало через
    /// `MCPDispatchLogic.result(for:)` (content-блоки, `isError`, `structuredContent`) — хелпер
    /// его не переформатирует второй раз, только переносит как есть в поле `result` JSON-RPC.
    /// `.error` — отказ уровня провода (рассогласование версии, кадр слишком большой), который
    /// агент обязан увидеть как ошибку вызова, а не как молчаливое зависание.
    static func jsonRPCResponse(id: MCPRequestID, wireOutcome: MCPWireResponse.Outcome) -> MCPResponse {
        switch wireOutcome {
        case .result(let value):
            return .result(id: id, value)
        case .error(let wireError):
            return .failure(id: id, .internalError(wireError.errorDescription ?? "Kekoso MCP wire error"))
        }
    }
}

// MARK: - notifications/cancelled

private extension MCPCallProxy {
    /// Неизвестный или отсутствующий `requestId` — молчаливый no-op на всех уровнях: сначала
    /// здесь (нечего канонизировать), затем если `wireID(forExternalID:)` не находит активный
    /// вызов под этим внешним `id` (уже завершился или никогда не начинался) — тоже no-op, той же
    /// причиной, что раньше проверялась внутри `MCPCancellationRegistry.cancel`.
    ///
    /// Три независимых действия, не одно (REV-1): `registry.cancel` гасит дальнейшие
    /// `notifications/progress`/ответ на этой стороне немедленно и синхронно; `tasks[externalKey]?.cancel()`
    /// снимает локальный `Task`, ждущий `socketClient.send(...)` (кооперативно — `Task.cancel()`
    /// не прерывает блокирующие `read(2)`/`write(2)` внутри него, см. doc-комментарий типа); и
    /// `socketClient.cancel(requestID:)` — единственное из трёх, что доходит до **приложения**,
    /// и единственное, что говорит на языке провода — идентификатором провода, не внешним `id`
    /// (REV-23): без него работа (например, распознавание файла) продолжалась бы там неопределённо
    /// долго после того, как хелпер уже замолчал локально. Порядок не случаен: сначала гасим
    /// исходящий канал, потом снимаем локальную задачу, и только потом уходим в сеть — так
    /// `shouldSendResponse` уже вернёт `false`, даже если `socketClient.send` успеет получить ответ
    /// раньше, чем кадр отмены дойдёт до приложения.
    func handleCancellation(_ notification: MCPNotification) async {
        guard let rawRequestID = notification.params?["requestId"],
              let externalKey = Self.canonicalKey(for: rawRequestID),
              let wireID = registry.wireID(forExternalID: externalKey) else { return }
        registry.cancel(requestID: wireID)
        tasks[externalKey]?.cancel()
        await socketClient.cancel(requestID: wireID)
    }
}

// MARK: - Канонизация внешнего id (локальный ключ, не идентификатор провода)

private extension MCPCallProxy {
    /// Канонизирует внешний JSON-RPC `id` в строку — ключ `tasks` и `externalID` для реестра,
    /// **не** идентификатор провода (см. doc-комментарий типа, REV-23): тот генерируется отдельно
    /// в `MCPCancellationRegistry.register(externalID:progressToken:)`.
    static func canonicalKey(for id: MCPRequestID) -> String {
        switch id {
        case .string(let value): return value
        case .number(let value): return String(value)
        }
    }

    /// `requestId` в `notifications/cancelled` приходит как `MCPValue` (поле произвольного
    /// уведомления), а не как типизированный `MCPRequestID` — раздел провода этого сообщения
    /// такой типизации не задаёт. Строка и целое — единственные виды, которые встречаются
    /// в `id` по JSON-RPC 2.0; что-то ещё — испорченное сообщение, и `nil` здесь не ошибка
    /// разбора, а решение молча проигнорировать то, что канонизировать нечем.
    static func canonicalKey(for value: MCPValue) -> String? {
        if let string = value.string { return string }
        if let number = value.int { return String(number) }
        return nil
    }
}

// MARK: - Запись в stdout

private extension MCPCallProxy {
    func sendResponse(_ response: MCPResponse) async {
        await writeFrame(response)
    }

    func sendNotification(_ notification: MCPNotification) async {
        await writeFrame(notification)
    }

    /// Обрамление кадра — общее с рукопожатием (`MCPStdio.write`), а не своя копия: разъехавшись,
    /// копии разъедутся именно в переводе строки, то есть в том, что ломает транспорт молча.
    func writeFrame(_ message: some Encodable) async {
        await MCPStdio.writeFrame(message)
    }
}
