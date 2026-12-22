//
//  RecordingRecoveryLogic.swift
//  Kekoso
//

import Foundation

/// Что делать с записью, когда железо под ней поменялось.
nonisolated enum RecordingRecoveryOutcome: Equatable {
    /// Продолжать запись тем, что осталось. Дорожки в наборе — те, что ещё живы.
    case continueRecording(tracks: Set<RecordingTrack>)

    /// Пересобрать агрегат на новом устройстве вывода и продолжить писать в те же файлы.
    case rebuildAggregate

    /// Завершить запись штатно, сохранив всё записанное. Строка — причина для человека.
    case finish(reason: String)
}

/// Решения восстановления записи созвона.
///
/// Правило, из которого выведено всё остальное: **час разговора нельзя терять**. Поэтому
/// исчезновение одной дорожки не останавливает запись, смена устройства вывода не начинает новый
/// файл, а исчерпание попыток пересборки заканчивается сохранением, а не потерей.
///
/// Молчаливая остановка запрещена по тому же правилу, которое действует в диктовке (AC13 фичи
/// `microphone-selection`): любой исход, меняющий ход записи, обязан дойти до человека.
nonisolated enum RecordingRecoveryLogic {
    /// Сколько раз пробовать пересобрать агрегат подряд, прежде чем признать попытки
    /// исчерпанными.
    ///
    /// Три — компромисс: одна попытка не переживает нормального переключения устройств (пока
    /// новый вывод поднимается, HAL успевает ответить «устройства нет»), а бесконечные попытки
    /// на сломанном железе крутились бы весь созвон, создавая и снося устройства.
    static let maximumRebuildAttempts = 3

    /// Дорожка исчезла посреди записи.
    static func trackLost(_ track: RecordingTrack, remaining: Set<RecordingTrack>) -> RecordingRecoveryOutcome {
        let left = remaining.subtracting([track])
        guard !left.isEmpty else {
            // Не осталось ничего: писать нечего, и продолжать «запись», в которой нет ни одного
            // источника, значит показывать человеку идущий таймер над пустотой.
            return .finish(reason: Localized.text("Both audio sources are gone — the recording was saved."))
        }
        return .continueRecording(tracks: left)
    }

    /// Устройство вывода сменилось.
    static func outputDeviceChanged(attemptsSoFar: Int) -> RecordingRecoveryOutcome {
        guard attemptsSoFar < maximumRebuildAttempts else {
            return .finish(reason: Localized.text("""
                Kekoso could not follow the audio output change — the recording was saved.
                """))
        }
        return .rebuildAggregate
    }

    /// Пересобрать агрегат не удалось.
    static func rebuildFailed(attemptsSoFar: Int) -> RecordingRecoveryOutcome {
        outputDeviceChanged(attemptsSoFar: attemptsSoFar)
    }

    /// Сбрасывается ли счётчик попыток. Удачная пересборка обнуляет его: три переключения
    /// наушников за час — нормальная жизнь, а не признак поломки, и упираться в потолок из-за
    /// накопленных за час удачных попыток запись не должна.
    static func attemptsAfterSuccessfulRebuild() -> Int { 0 }
}
