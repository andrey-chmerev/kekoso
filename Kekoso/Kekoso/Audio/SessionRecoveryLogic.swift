//
//  SessionRecoveryLogic.swift
//  Kekoso
//

import Foundation

/// Чистое решение о следующем шаге восстановления `AVCaptureSession` после того, как
/// `AVCaptureSessionRuntimeError` сообщил об отвале входа посреди записи (R11, AC6).
///
/// Обёртка над `AudioDeviceLogic.shouldRetry`/`restartDelay`/`exhaustedOutcome()` в виде ОДНОГО
/// решения на попытку — вызывающему коду (`MicrophoneCapture.attemptRecovery`) не нужно сверять
/// три отдельных факта самому, а тестировать связку «сколько было попыток → что делать дальше»
/// можно без живого `AVCaptureSession`, которого в юнит-тесте нет.
nonisolated enum SessionRecoveryLogic {
    /// Что делать с попыткой восстановления, которая только что провалилась.
    enum Step: Equatable {
        /// Подождать `delay` секунд и попробовать ещё раз.
        case retry(after: TimeInterval)

        /// Попытки исчерпаны — отдать наружу исход, которым завершится запись.
        case giveUp(DeviceChangeOutcome)
    }

    /// Решает следующий шаг по числу уже сделанных неудачных попыток.
    static func nextStep(attemptsSoFar: Int) -> Step {
        guard AudioDeviceLogic.shouldRetry(attemptsSoFar: attemptsSoFar) else {
            return .giveUp(AudioDeviceLogic.exhaustedOutcome())
        }
        return .retry(after: AudioDeviceLogic.restartDelay)
    }

    /// Можно ли начать новую попытку восстановления прямо сейчас.
    ///
    /// Защита от петли переинициализации (см. шапку `MicrophoneCapture.swift`): рекнфигурация
    /// входа сама способна породить повторное `AVCaptureSessionRuntimeError`-уведомление (или
    /// прийти ещё раз, пока предыдущая попытка уже ждёт паузу `restartDelay`) — второй
    /// параллельный цикл восстановления в этом случае не заводится, продолжается уже идущий.
    static func canStartRecovery(isAlreadyRecovering: Bool) -> Bool {
        !isAlreadyRecovering
    }
}
