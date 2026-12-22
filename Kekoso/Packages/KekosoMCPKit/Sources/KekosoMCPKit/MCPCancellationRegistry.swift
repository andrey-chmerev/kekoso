//
//  MCPCancellationRegistry.swift
//  KekosoMCPKit
//

import Foundation

/// Чистое состояние прокси `tools/call` (`KekosoMCP/MCPCallProxy.swift`) между тем, что знает
/// исходный JSON-RPC запрос агента, и тем, что позже приходит от приложения по проводу
/// (`MCPWireProgress`, финальный `MCPWireResponse`).
///
/// **`requestID` провода — не внешний JSON-RPC `id` клиента (REV-23).** Реестр исполняющихся
/// вызовов на стороне приложения один на весь сервер, а внешний `id` каждый клиент выбирает сам
/// и почти всегда начинает с малых последовательных чисел (`1`, `2`, `3`…) — два одновременно
/// подключённых агента (например Claude Code и Codex рядом) независимо придут к одному и тому же
/// `id`, и кадром отмены со своим `id = 1` один из них молча отменит чужой вызов с тем же `id`.
/// Поэтому `register(externalID:progressToken:)` не принимает готовый ключ провода, а сам
/// генерирует непредсказуемый `UUID` и держит приватное соответствие «внешний `id` клиента →
/// идентификатор провода» внутри одного экземпляра реестра — то есть внутри одного экземпляра
/// хелпера, то есть одного агента. Угадать чужой идентификатор с этой стороны стало нечем: он
/// не выводится из того, что видел вызывающий, и никогда не покидает процесс, кроме как в
/// `MCPWireRequest.requestID`/`MCPWireProgress.requestID`, которые видит только приложение.
///
/// Внешний `id` (в каноническом строковом виде, см. `MCPCallProxy.canonicalKey(for:)`) остаётся
/// нужен для одной вещи — найти по нему идентификатор провода, когда приходит
/// `notifications/cancelled` (тот всегда несёт `id` исходного `tools/call`, а не `progressToken`
/// по спецификации): `wireID(forExternalID:)`.
///
/// Тип — значение, а не класс с внутренним состоянием (тот же приём, что `MCPLineBuffer` из
/// `MCPStdioLogic.swift`): решение и хранение состояния проверяются тестом синхронными вызовами,
/// без единого потока или сокета. `MCPCallProxy` заворачивает мутирующие вызовы в свою
/// собственную синхронизацию (актор) — этот тип её не предполагает и не навязывает.
public struct MCPCancellationRegistry: Sendable {
    private struct Call: Sendable {
        let externalID: String
        let progressToken: MCPValue?
        var cancelled = false
    }

    private var calls: [String: Call] = [:]
    private var wireIDsByExternalID: [String: String] = [:]

    public init() {}

    /// Заводит запись о начавшемся вызове `tools/call` и возвращает свежесгенерированный
    /// идентификатор провода — тот, что дальше уйдёт приложению в `MCPWireRequest.requestID`.
    ///
    /// - Parameter externalID: канонический внешний JSON-RPC `id` запроса — используется только
    ///   как ключ обратного поиска для будущей отмены, на провод не попадает.
    /// - Parameter progressToken: значение `_meta.progressToken` исходного запроса, или `nil`,
    ///   если агент его не прислал. `nil` не смешивается с «вызов не зарегистрирован» —
    ///   `progressNotification` для такого вызова обязана продолжать отдавать `nil`, но по
    ///   другой причине (R7: сервер не навязывает прогресс тому, кто его не просил).
    @discardableResult
    public mutating func register(externalID: String, progressToken: MCPValue?) -> String {
        let wireID = UUID().uuidString
        calls[wireID] = Call(externalID: externalID, progressToken: progressToken)
        wireIDsByExternalID[externalID] = wireID
        return wireID
    }

    /// Идентификатор провода активного вызова, заведённого под этим внешним `id` — или `nil`,
    /// если такого вызова нет (уже завершился через `finish` либо никогда не начинался). Это
    /// единственный путь снаружи от внешнего `id` к идентификатору провода: `notifications/cancelled`
    /// не знает про UUID, только про `id`, который сам когда-то прислал.
    public func wireID(forExternalID externalID: String) -> String? {
        wireIDsByExternalID[externalID]
    }

    /// Число исполняющихся вызовов, известных реестру — используется только тестом, что
    /// проверяет отсутствие утечки соответствия «внешний id → провод» после `finish`.
    public var activeCallCount: Int {
        calls.count
    }

    /// Помечает вызов отменённым.
    ///
    /// Неизвестный `requestID` — не ошибка и не событие вовсе: спецификация
    /// `notifications/cancelled` прямо требует игнорировать отмену запроса, который уже
    /// завершился или никогда не существовал, а не отвечать на неё чем бы то ни было.
    public mutating func cancel(requestID: String) {
        guard calls[requestID] != nil else { return }
        calls[requestID]?.cancelled = true
    }

    /// Убирает запись по завершении вызова — успешному или нет.
    ///
    /// Без этого шага реестр рос бы без ограничения за долгую сессию, в которой агент вызывает
    /// инструменты часами; после `finish` дальнейший `progressNotification`/`shouldSendResponse`
    /// по тому же `requestID` ведёт себя так же, как для никогда не существовавшего вызова —
    /// это не отдельное правило, а следствие того, что запись просто исчезла из состояния.
    ///
    /// Вычищает и обратное соответствие «внешний id → провод» (REV-23) — иначе `register`
    /// закрыл бы одну утечку (угадываемость идентификатора провода) ценой другой (внешние `id`,
    /// накапливающиеся в `wireIDsByExternalID` без ограничения за ту же долгую сессию).
    public mutating func finish(requestID: String) {
        guard let call = calls.removeValue(forKey: requestID) else { return }
        wireIDsByExternalID.removeValue(forKey: call.externalID)
    }

    /// Переводит `MCPWireProgress`, пришедший от приложения, в исходящий `notifications/progress`
    /// — либо `nil`, если слать нечего.
    ///
    /// `nil` — намеренный результат в трёх разных случаях, которые вызывающий не обязан различать
    /// между собой: вызов не зарегистрирован (неизвестный `requestID` или уже завершившийся),
    /// агент не присылал `progressToken`, либо (AC5) вызов уже отменён — после
    /// `notifications/cancelled` не уходит ни одного дальнейшего сообщения, включая прогресс,
    /// который приложение могло прислать до того, как само узнало об отмене.
    ///
    /// `total` фиксирован в `1` намеренно: `fraction` из `MCPWireProgress` уже нормализован
    /// в `[0, 1]` (тот же смысл, что у колбэка `FileTranscribing.transcribe`), и вычислять
    /// вторую пару чисел ради того же отношения незачем.
    public func progressNotification(
        requestID: String, fraction: Double, message: String? = nil
    ) -> MCPNotification? {
        guard let call = calls[requestID], !call.cancelled, let token = call.progressToken else { return nil }
        var fields: [String: MCPValue] = [
            "progressToken": token,
            "progress": .double(fraction),
            "total": .double(1)
        ]
        if let message { fields["message"] = .string(message) }
        return MCPNotification(method: "notifications/progress", params: .object(fields))
    }

    /// Решает, стоит ли ещё отправлять финальный ответ `tools/call`.
    ///
    /// `false` после отмены (AC5) вне зависимости от того, что вернуло приложение: агент,
    /// приславший `notifications/cancelled`, по спецификации не ждёт ответа на этот запрос
    /// вовсе, и прислать его — значило бы говорить в закрытый канал.
    public func shouldSendResponse(requestID: String) -> Bool {
        calls[requestID]?.cancelled != true
    }
}
