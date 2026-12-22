//
//  SessionRecoveryCoordinatorTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты восстановления `AVCaptureSession` после отвала входа посреди записи (R11, AC6) —
/// решение «повторить попытку / сдаться» (`SessionRecoveryLogic`) и сам цикл (`
/// SessionRecoveryCoordinator`). Вынесены из `MicrophoneCaptureTests.swift` отдельным файлом,
/// чтобы не раздувать его сверх порога `swiftlint` (см. `plan.md`, задача 9).
///
/// Живой `AVCaptureSession` и реальное исчезновение устройства здесь не воспроизводятся — ниже
/// проверяется чистая логика и цикл координатора на подставных замыканиях, без единого
/// обращения к железу или живому захвату.
@Suite("Восстановление сессии после отвала входа (SessionRecoveryLogic / SessionRecoveryCoordinator)")
struct SessionRecoveryCoordinatorTests {
    @Test("следующий шаг восстановления — повтор с паузой AudioDeviceLogic.restartDelay, пока попытки не исчерпаны")
    func sessionRecoveryNextStepRetriesWithinBudget() {
        let step = SessionRecoveryLogic.nextStep(attemptsSoFar: 0)

        guard case .retry(let delay) = step else {
            Issue.record("ожидался .retry — попытки ещё не исчерпаны")
            return
        }
        #expect(delay == AudioDeviceLogic.restartDelay)
    }

    @Test("следующий шаг восстановления — сдаться исходом exhaustedOutcome() после исчерпания попыток")
    func sessionRecoveryNextStepGivesUpAfterBudget() {
        let step = SessionRecoveryLogic.nextStep(attemptsSoFar: AudioDeviceLogic.maxRestartAttempts)

        guard case .giveUp(let outcome) = step else {
            Issue.record("ожидался .giveUp — бюджет попыток исчерпан")
            return
        }
        #expect(outcome == AudioDeviceLogic.exhaustedOutcome())
    }

    @Test("новый цикл восстановления нельзя начать поверх уже идущего — защита от петли переинициализации")
    func sessionRecoveryCanStartRecoveryGuardsAgainstReentry() {
        #expect(SessionRecoveryLogic.canStartRecovery(isAlreadyRecovering: false))
        #expect(!SessionRecoveryLogic.canStartRecovery(isAlreadyRecovering: true))
    }

    @Test("координатор восстановления отдаёт resumed(deviceName:), если попытка удалась сразу")
    func recoveryCoordinatorSucceedsOnFirstAttempt() async {
        let coordinator = SessionRecoveryCoordinator()
        let queue = DispatchQueue(label: "app.kekoso.KekosoTests.recovery.success")

        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<DeviceChangeOutcome, Never>) in
            coordinator.begin(
                queue: queue,
                attemptRebuild: { .resumed(deviceName: "AirPods Pro") },
                report: { outcome in continuation.resume(returning: outcome) }
            )
        }

        #expect(outcome == .resumed(deviceName: "AirPods Pro"))
        #expect(!coordinator.isRecovering, "цикл должен завершиться, а не остаться висеть в состоянии «идёт»")
    }

    @Test("координатор восстановления повторяет неудачную попытку и в итоге отдаёт успех")
    func recoveryCoordinatorRetriesThenSucceeds() async {
        let coordinator = SessionRecoveryCoordinator()
        let queue = DispatchQueue(label: "app.kekoso.KekosoTests.recovery.retry")
        let attempts = RecoveryAttemptCounter()

        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<DeviceChangeOutcome, Never>) in
            coordinator.begin(
                queue: queue,
                attemptRebuild: {
                    attempts.increment() == 1 ? nil : .resumed(deviceName: "MacBook Pro Microphone")
                },
                report: { outcome in continuation.resume(returning: outcome) }
            )
        }

        #expect(outcome == .resumed(deviceName: "MacBook Pro Microphone"))
        #expect(attempts.value == 2, "первая попытка должна была провалиться, вторая — удаться")
    }

    @Test("координатор восстановления сдаётся исходом exhaustedOutcome() после исчерпания всех попыток")
    func recoveryCoordinatorGivesUpAfterExhaustingAttempts() async {
        let coordinator = SessionRecoveryCoordinator()
        let queue = DispatchQueue(label: "app.kekoso.KekosoTests.recovery.exhausted")
        let attempts = RecoveryAttemptCounter()

        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<DeviceChangeOutcome, Never>) in
            coordinator.begin(
                queue: queue,
                attemptRebuild: {
                    attempts.increment()
                    return nil
                },
                report: { outcome in continuation.resume(returning: outcome) }
            )
        }

        #expect(outcome == AudioDeviceLogic.exhaustedOutcome())
        #expect(attempts.value == AudioDeviceLogic.maxRestartAttempts + 1, "первая попытка плюс все повторы")
        #expect(!coordinator.isRecovering)
    }

    @Test("cancelPending останавливает цикл — запланированная попытка после отмены не срабатывает")
    func recoveryCoordinatorCancelPendingStopsScheduledRetry() async throws {
        let coordinator = SessionRecoveryCoordinator()
        let queue = DispatchQueue(label: "app.kekoso.KekosoTests.recovery.cancel")
        let attempts = RecoveryAttemptCounter()

        coordinator.begin(
            queue: queue,
            attemptRebuild: {
                attempts.increment()
                return nil
            },
            report: { _ in Issue.record("report не должен был сработать — цикл отменён пользователем") }
        )
        // Первая попытка происходит синхронно внутри `begin()`, до планирования паузы.
        #expect(attempts.value == 1)

        coordinator.cancelPending()
        #expect(!coordinator.isRecovering)

        // Ждём дольше, чем окно паузы между попытками — если бы отмена не сработала, вторая
        // попытка случилась бы в этом окне.
        try await Task.sleep(nanoseconds: UInt64((AudioDeviceLogic.restartDelay + 0.2) * 1_000_000_000))
        #expect(attempts.value == 1, "после отмены новая попытка не должна была случиться")
    }

    @Test("повторный begin() поверх уже идущего цикла игнорируется — защита от второго параллельного цикла")
    func recoveryCoordinatorIgnoresSecondBeginWhileAlreadyRecovering() {
        let coordinator = SessionRecoveryCoordinator()
        let queue = DispatchQueue(label: "app.kekoso.KekosoTests.recovery.reentrant")
        let attempts = RecoveryAttemptCounter()

        coordinator.begin(
            queue: queue,
            attemptRebuild: {
                attempts.increment()
                return nil
            },
            report: { _ in }
        )
        #expect(coordinator.isRecovering)

        coordinator.begin(
            queue: queue,
            attemptRebuild: {
                attempts.increment()
                return .resumed(deviceName: nil)
            },
            report: { _ in }
        )

        #expect(attempts.value == 1, "второй begin() не должен был запустить ещё одну попытку поверх первой")
        coordinator.cancelPending()
    }
}

/// Потокобезопасный счётчик попыток восстановления для тестов выше — `attemptRebuild`
/// зовётся координатором на подставной `DispatchQueue`, не на потоке теста, поэтому обычный
/// `var` без блокировки был бы гонкой (тот же образец, что `CaptureBufferState` в
/// `AudioThreadState.swift`).
private nonisolated final class RecoveryAttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    /// Увеличивает счётчик и возвращает новое значение — атомарно, без гонки между чтением и
    /// записью.
    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
