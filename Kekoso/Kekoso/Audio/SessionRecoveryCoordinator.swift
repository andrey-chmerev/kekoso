//
//  SessionRecoveryCoordinator.swift
//  Kekoso
//

import Foundation

/// Оркестрирует цикл восстановления `AVCaptureSession` после того, как выбранное устройство
/// отвалилось посреди записи (R11, AC6): считает попытки, ставит паузу между ними и решает,
/// когда сдаться (`SessionRecoveryLogic`). Сама пересборка входа и `startRunning()` остаётся
/// снаружи, у вызывающего кода (`MicrophoneCapture`), потому что она требует прямого доступа к
/// `AVCaptureSession`, живущему на его `sessionQueue` — этот тип о самом железе ничего не знает.
///
/// Вынесен отдельным классом, а не россыпью свойств в `MicrophoneCapture`, ровно затем, чтобы
/// state цикла восстановления (флаг «идёт», счётчик попыток, отложенная попытка) не раздувал и
/// без того длинный файл бэкенда захвата.
///
/// Не изолирован актором намеренно: как и `attachedInput`/`isSessionConfigured` у
/// `MicrophoneCapture`, вызывается исключительно с его `sessionQueue` — сериальность этой
/// очереди и есть защита состояния, отдельной блокировки не требуется.
nonisolated final class SessionRecoveryCoordinator: @unchecked Sendable {
    private var attempt = 0
    private var pendingWorkItem: DispatchWorkItem?
    private(set) var isRecovering = false

    /// Стартует цикл восстановления, если он ещё не идёт (`SessionRecoveryLogic
    /// .canStartRecovery`) — повторное `AVCaptureSessionRuntimeError`, пришедшее, пока
    /// предыдущий цикл ещё ждёт паузу между попытками, не заводит второй цикл поверх первого.
    ///
    /// - Parameters:
    ///   - queue: очередь, на которой планируются отложенные попытки (`sessionQueue` вызывающего).
    ///   - attemptRebuild: одна попытка — пересобрать вход и поднять сессию; `nil`, если попытка
    ///     не удалась (тогда координатор либо запланирует следующую, либо сдастся).
    ///   - report: зовётся ровно один раз на весь цикл — итоговый исход, успех или отказ.
    func begin(
        queue: DispatchQueue,
        attemptRebuild: @escaping () -> DeviceChangeOutcome?,
        report: @escaping (DeviceChangeOutcome) -> Void
    ) {
        guard SessionRecoveryLogic.canStartRecovery(isAlreadyRecovering: isRecovering) else { return }
        isRecovering = true
        attempt = 0
        step(queue: queue, attemptRebuild: attemptRebuild, report: report)
    }

    /// Отменяет запланированную попытку — вызывается, когда пользователь остановил запись сам
    /// (`stop()`/`cancel()`) раньше, чем истекла пауза между попытками: сессия не должна
    /// подняться заново уже после того, как пользователь её остановил.
    func cancelPending() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        isRecovering = false
    }

    private func step(
        queue: DispatchQueue,
        attemptRebuild: @escaping () -> DeviceChangeOutcome?,
        report: @escaping (DeviceChangeOutcome) -> Void
    ) {
        if let outcome = attemptRebuild() {
            finish(outcome: outcome, report: report)
            return
        }

        switch SessionRecoveryLogic.nextStep(attemptsSoFar: attempt) {
        case .retry(let delay):
            attempt += 1
            let workItem = DispatchWorkItem { [weak self] in
                self?.step(queue: queue, attemptRebuild: attemptRebuild, report: report)
            }
            pendingWorkItem = workItem
            queue.asyncAfter(deadline: .now() + delay, execute: workItem)
        case .giveUp(let outcome):
            finish(outcome: outcome, report: report)
        }
    }

    private func finish(outcome: DeviceChangeOutcome, report: @escaping (DeviceChangeOutcome) -> Void) {
        isRecovering = false
        pendingWorkItem = nil
        attempt = 0
        report(outcome)
    }
}
