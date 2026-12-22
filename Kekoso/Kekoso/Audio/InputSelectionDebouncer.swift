//
//  InputSelectionDebouncer.swift
//  Kekoso
//

import Foundation

/// Откладывает применение выбора устройства ввода на окно дебаунса (AC13) и схлопывает серию
/// быстрых кликов в одно применение — всегда ПОСЛЕДНЕГО запрошенного устройства, а не того, с
/// которым работа была поставлена в очередь.
///
/// Зачем откладывать вообще: сам выбор дёшев (запись uid в источник истины), а его применение —
/// нет, это пересборка `AVCaptureDeviceInput` и графа сессии. Человек, щёлкающий по списку
/// устройств быстрее, чем поднимается захват, иначе получал бы пересборку на каждый клик.
///
/// Вынесен отдельным типом по тому же образцу и ровно затем же, что `SessionRecoveryCoordinator`
/// рядом: состояние цикла (отложенная работа, последний запрошенный uid, момент прошлого
/// запроса) не должно раздувать и без того длинный файл бэкенда захвата. Само правило «внутри
/// окна — схлопнуть» здесь не живёт, оно общее (`InputSelectionLogic`/`DebounceWindow`).
///
/// Не изолирован актором намеренно: как и `SessionRecoveryCoordinator`, вызывается
/// исключительно с `sessionQueue` владельца — сериальность этой очереди и есть защита
/// состояния, отдельной блокировки не требуется.
nonisolated final class InputSelectionDebouncer: @unchecked Sendable {
    private var pendingWorkItem: DispatchWorkItem?
    private var pendingUID: String?
    private var lastRequestTime: DispatchTime?

    /// Регистрирует запрос на выбор и планирует его применение через окно дебаунса. Если
    /// внутри окна уже есть запланированное срабатывание, второе не заводится — оно и так
    /// применит актуальный `pendingUID` на момент огня.
    ///
    /// - Parameters:
    ///   - uid: запрошенное устройство; `nil` — возврат к системному умолчанию.
    ///   - queue: очередь, на которой планируется отложенное применение (`sessionQueue`
    ///     вызывающего) — она же единственная, с которой этот метод зовут.
    ///   - apply: собственно применение выбора, с последним запрошенным uid.
    func request(uid: String?, queue: DispatchQueue, apply: @escaping (String?) -> Void) {
        let now = DispatchTime.now()
        let elapsed = DebounceWindow.secondsElapsed(from: lastRequestTime, to: now)
        lastRequestTime = now
        pendingUID = uid

        if pendingWorkItem != nil, InputSelectionLogic.shouldCoalesce(elapsedSincePrevious: elapsed) {
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingWorkItem = nil
            apply(self.pendingUID)
        }
        pendingWorkItem = workItem
        queue.asyncAfter(deadline: .now() + InputSelectionLogic.debounceInterval, execute: workItem)
    }
}
