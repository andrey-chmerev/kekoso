//
//  RecordingRecoveryLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты решений восстановления записи созвона.
///
/// Все они выведены из одного правила: **час разговора нельзя терять**. Поэтому проверяется не
/// столько «правильно ли определили поломку», сколько «сохранили ли записанное при каждом
/// исходе».
@Suite("Восстановление записи созвона (RecordingRecoveryLogic)")
struct RecordingRecoveryLogicTests {
    @Test("Потеря микрофона не останавливает запись — системная дорожка продолжается")
    func losingMicrophoneKeepsRecording() {
        let outcome = RecordingRecoveryLogic.trackLost(.microphone, remaining: [.microphone, .system])
        #expect(outcome == .continueRecording(tracks: [.system]))
    }

    @Test("Потеря системной дорожки не останавливает запись — микрофон продолжается")
    func losingSystemKeepsRecording() {
        let outcome = RecordingRecoveryLogic.trackLost(.system, remaining: [.microphone, .system])
        #expect(outcome == .continueRecording(tracks: [.microphone]))
    }

    @Test("Когда обе дорожки потеряны, запись завершается с сохранением, а не молча")
    func losingBothFinishesWithReason() {
        let outcome = RecordingRecoveryLogic.trackLost(.system, remaining: [.system])
        guard case .finish(let reason) = outcome else {
            Issue.record("Ожидалось завершение, получено \(outcome)")
            return
        }
        #expect(reason.contains("saved"))
    }

    @Test("Смена устройства вывода — повод пересобрать агрегат, а не оборвать запись")
    func outputChangeRebuilds() {
        #expect(RecordingRecoveryLogic.outputDeviceChanged(attemptsSoFar: 0) == .rebuildAggregate)
        #expect(RecordingRecoveryLogic.outputDeviceChanged(attemptsSoFar: 1) == .rebuildAggregate)
    }

    @Test("Исчерпанные попытки пересборки завершают запись с сохранением и причиной")
    func exhaustedAttemptsFinish() {
        let outcome = RecordingRecoveryLogic.outputDeviceChanged(
            attemptsSoFar: RecordingRecoveryLogic.maximumRebuildAttempts
        )
        guard case .finish(let reason) = outcome else {
            Issue.record("Ожидалось завершение, получено \(outcome)")
            return
        }
        #expect(reason.contains("saved"))
    }

    @Test("Неудачная пересборка решается тем же правилом, что и смена устройства")
    func rebuildFailureFollowsTheSameRule() {
        let limit = RecordingRecoveryLogic.maximumRebuildAttempts
        #expect(
            RecordingRecoveryLogic.rebuildFailed(attemptsSoFar: 0)
                == RecordingRecoveryLogic.outputDeviceChanged(attemptsSoFar: 0)
        )
        #expect(
            RecordingRecoveryLogic.rebuildFailed(attemptsSoFar: limit)
                == RecordingRecoveryLogic.outputDeviceChanged(attemptsSoFar: limit)
        )
    }

    @Test("Удачная пересборка обнуляет счётчик — переключать наушники можно весь созвон")
    func successResetsAttempts() {
        #expect(RecordingRecoveryLogic.attemptsAfterSuccessfulRebuild() == 0)
        // Иначе три переключения за час исчерпали бы лимит, и четвёртое оборвало бы запись
        // при полностью исправном железе.
        let afterReset = RecordingRecoveryLogic.outputDeviceChanged(
            attemptsSoFar: RecordingRecoveryLogic.attemptsAfterSuccessfulRebuild()
        )
        #expect(afterReset == .rebuildAggregate)
    }
}
