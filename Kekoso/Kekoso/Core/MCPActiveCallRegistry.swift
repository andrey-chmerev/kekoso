//
//  MCPActiveCallRegistry.swift
//  Kekoso
//

import Foundation

// MARK: - Реестр исполняющихся вызовов (REV-1)

/// Отслеживает, какие `requestID` сейчас исполняются и какие уже отменены — общий для всех
/// соединений сервера (см. doc-комментарий `MCPSocketServer.activeCalls`), поэтому потокобезопасен
/// собственным `NSLock`, а не главным актором: кадр отмены и сам исполняющийся запрос почти
/// всегда живут на разных потоках приёма одновременно.
///
/// Два состояния на одну запись, не одно: `cancelHandlers` — колбэк, зарегистрированный
/// обработчиком, чтобы прервать конкретно свою работу (например, `Task.cancel()` в
/// `AppEnvironment.makeMCPRequestHandler(toolService:)`); `cancelledRequestIDs` — факт, что
/// отмена для этого `requestID` уже случилась, который обязан пережить и отсутствие
/// зарегистрированного колбэка (обработчик мог ещё не успеть его зарегистрировать), и его
/// исчезновение (колбэк зовётся не более одного раза и после этого не нужен). Без второго
/// состояния `MCPSocketServer.handleFrame` не смог бы решить «слать ли ответ» уже после того,
/// как колбэк отработал и был снят.
///
/// Отдельный файл, а не блок в `MCPSocketServer.swift` — тот подошёл к верхней границе
/// `file_length`, а этот тип и так самостоятелен: свой `MARK`, свои инварианты, используется
/// сервером только как значение.
///
/// `cancelledRequestIDs` ограничен по размеру (`cancelledCapacity`), а не растёт безостановочно
/// (REV-20): `cancel(requestID:)` пополняет множество **безусловно**, в том числе идентификаторами,
/// которых никто не регистрировал через `register(requestID:cancel:)` — поздний, повторный или
/// выдуманный кадр отмены от агента. Незавершённый обычным путём (`remove(requestID:)`) запрос
/// оставил бы такую запись в множестве навсегда. Лечение то же, что уже применено к
/// `MCPCallJournal.capacity` и к `TranscriptionQueue.completionResults`: старейшие идентификаторы
/// вытесняются по порядку появления при переполнении. Отменённый идентификатор обязан прожить
/// достаточно долго, чтобы подавить приходящие следом прогресс и ответ того же вызова — обычная
/// работа завершается и снимается через `remove(requestID:)` намного раньше, чем набежит
/// `cancelledCapacity` посторонних отмен, так что вытеснение задевает только записи, которым
/// уже давно некого гасить.
nonisolated final class MCPActiveCallRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelHandlers: [String: @Sendable () -> Void] = [:]
    private var cancelledRequestIDs: Set<String> = []

    /// Порядок появления записей в `cancelledRequestIDs` — сам `Set` порядок вставки не хранит,
    /// а вытеснению нужно знать, какая запись старейшая.
    private var cancelledRequestOrder: [String] = []

    /// Потолок `cancelledRequestIDs` — see doc-комментарий типа. Внедряемый (не статическая
    /// константа), тем же приёмом, что и `TranscriptionQueue.completionResultsCapacity`: реальный
    /// лимит тестировать сотнями поддельных отмен дорого, а чистое поведение вытеснения — дёшево
    /// на маленьком значении.
    nonisolated static let defaultCancelledCapacity = 200
    private let cancelledCapacity: Int

    init(cancelledCapacity: Int = MCPActiveCallRegistry.defaultCancelledCapacity) {
        self.cancelledCapacity = cancelledCapacity
    }

    /// Зовётся обработчиком перед началом долгой работы — единственный момент, когда он ещё
    /// не выполнил ни шагу и может безопасно передать способ её прервать.
    func register(requestID: String, cancel: @escaping @Sendable () -> Void) {
        lock.lock()
        cancelHandlers[requestID] = cancel
        lock.unlock()
    }

    /// Снимает запись после того, как обработчик уже вернул финальный ответ — дальнейший,
    /// запоздавший кадр отмены того же `requestID` не находит, что отменять (тот же принцип
    /// молчаливого игнорирования неизвестного `requestID`, что и в `MCPCancellationRegistry`
    /// на стороне хелпера).
    func remove(requestID: String) {
        lock.lock()
        cancelHandlers.removeValue(forKey: requestID)
        cancelledRequestIDs.remove(requestID)
        lock.unlock()
    }

    /// Кадр отмены для `requestID`: помечает вызов отменённым (гасит дальнейшие кадры прогресса
    /// и финальный ответ — см. `isCancelled(requestID:)`) и, если исполнение уже успело
    /// зарегистрировать свой способ прерваться, зовёт его немедленно.
    func cancel(requestID: String) {
        lock.lock()
        if !cancelledRequestIDs.contains(requestID) {
            cancelledRequestIDs.insert(requestID)
            cancelledRequestOrder.append(requestID)
            evictOldestCancelledIfNeeded()
        }
        let handler = cancelHandlers[requestID]
        lock.unlock()
        handler?()
    }

    /// Вытесняет старейшие записи `cancelledRequestIDs` сверх `cancelledCapacity` — REV-20:
    /// вызывается уже под захваченным `lock`, отдельно не блокирует.
    private func evictOldestCancelledIfNeeded() {
        guard cancelledRequestOrder.count > cancelledCapacity else { return }
        let overflow = cancelledRequestOrder.count - cancelledCapacity
        for requestID in cancelledRequestOrder.prefix(overflow) {
            cancelledRequestIDs.remove(requestID)
        }
        cancelledRequestOrder.removeFirst(overflow)
    }

    func isCancelled(requestID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledRequestIDs.contains(requestID)
    }
}
