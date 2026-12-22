//
//  CompletionNotifierLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты чистой логики уведомителя о завершении пакета (`CompletionNotifierLogic`, R29):
/// момент запроса разрешения и решение «слать или не слать» сводное уведомление.
/// `UNUserNotificationCenter` здесь не участвует — покрывается только чистая логика,
/// в точности как `TranscriptionQueueLogic`/`PermissionsUnlockLogic`.
@Suite("Уведомитель о завершении (CompletionNotifierLogic)")
struct CompletionNotifierLogicTests {
    // MARK: - Правило 1: одно сводное уведомление на пакет

    @Test("пакет из десяти завершённых файлов даёт ровно одно решение «слать»")
    func batchOfTenGivesExactlyOneNotifyDecision() {
        let decision = CompletionNotifierLogic.shouldNotify(
            windowActive: false,
            sectionOpen: false,
            completedCount: 10,
            alreadyNotified: false
        )

        #expect(decision)
    }

    @Test("повторный вызов для того же пакета уведомления не даёт — он уже отправлен")
    func repeatedCallForSameBatchDoesNotNotifyAgain() {
        // Тот же пакет из десяти файлов, но `alreadyNotified` уже `true` — как если бы
        // очередь опустела ещё раз без нового `queueDidBecomeBusy()` между вызовами.
        let decision = CompletionNotifierLogic.shouldNotify(
            windowActive: false,
            sectionOpen: false,
            completedCount: 10,
            alreadyNotified: true
        )

        #expect(!decision)
    }

    @Test("пустая очередь (ничего не завершилось) уведомления не даёт")
    func emptyQueueDoesNotNotify() {
        let decision = CompletionNotifierLogic.shouldNotify(
            windowActive: false,
            sectionOpen: false,
            completedCount: 0,
            alreadyNotified: false
        )

        #expect(!decision)
    }

    // MARK: - Правило 2: окно активно и раздел открыт — молчание

    @Test("окно активно и раздел Transcribe открыт — уведомления нет")
    func activeWindowWithOpenSectionSuppressesNotification() {
        let decision = CompletionNotifierLogic.shouldNotify(
            windowActive: true,
            sectionOpen: true,
            completedCount: 1,
            alreadyNotified: false
        )

        #expect(!decision)
    }

    @Test("окно активно, но раздел Transcribe не открыт — уведомление всё равно уходит")
    func activeWindowOnAnotherSectionStillNotifies() {
        // Результат не виден пользователю, если он смотрит на другой раздел — активность
        // одного лишь окна недостаточна для молчания (см. doc-комментарий `shouldNotify`).
        let decision = CompletionNotifierLogic.shouldNotify(
            windowActive: true,
            sectionOpen: false,
            completedCount: 1,
            alreadyNotified: false
        )

        #expect(decision)
    }

    @Test("раздел Transcribe открыт, но окно неактивно — уведомление всё равно уходит")
    func openSectionOnInactiveWindowStillNotifies() {
        let decision = CompletionNotifierLogic.shouldNotify(
            windowActive: false,
            sectionOpen: true,
            completedCount: 1,
            alreadyNotified: false
        )

        #expect(decision)
    }

    // MARK: - Правило 3: момент запроса разрешения

    @Test("короткий файл разрешения не просит")
    func shortFileDoesNotRequestPermission() {
        let decision = CompletionNotifierLogic.shouldRequestPermission(
            duration: 60,
            hasRequestedBefore: false
        )

        #expect(!decision)
    }

    @Test("первый длинный файл просит разрешение")
    func firstLongFileRequestsPermission() {
        let decision = CompletionNotifierLogic.shouldRequestPermission(
            duration: CompletionNotifierLogic.longFileThreshold,
            hasRequestedBefore: false
        )

        #expect(decision)
    }

    @Test("второй длинный файл повторно разрешение не просит")
    func secondLongFileDoesNotRequestPermissionAgain() {
        let decision = CompletionNotifierLogic.shouldRequestPermission(
            duration: CompletionNotifierLogic.longFileThreshold * 2,
            hasRequestedBefore: true
        )

        #expect(!decision)
    }

    @Test("порог длинного файла — сравнение по длительности, не по постановке в очередь")
    func longFileThresholdIsAboutDurationOnly() {
        #expect(!CompletionNotifierLogic.isLongFile(duration: CompletionNotifierLogic.longFileThreshold - 1))
        #expect(CompletionNotifierLogic.isLongFile(duration: CompletionNotifierLogic.longFileThreshold))
    }

    // MARK: - Правило 4: ошибка не даёт отдельного уведомления

    @Test("пакет, целиком завершившийся ошибками, решает так же, как пакет успехов — своего пути для ошибки нет")
    func batchOfOnlyFailuresDecidesSameAsBatchOfSuccesses() {
        // `CompletionNotifierLogic` не различает исход задач — только их количество
        // (см. doc-комментарий `shouldNotify`): у типа нет отдельной функции или ветки для
        // «уведомить об ошибке», поэтому пакет из одних отказов и пакет из одних успехов дают
        // одно и то же решение — единственное сводное уведомление, а не персональное на отказ.
        let failuresOnly = CompletionNotifierLogic.shouldNotify(
            windowActive: false,
            sectionOpen: false,
            completedCount: 3,
            alreadyNotified: false
        )
        let successesOnly = CompletionNotifierLogic.shouldNotify(
            windowActive: false,
            sectionOpen: false,
            completedCount: 3,
            alreadyNotified: false
        )

        #expect(failuresOnly == successesOnly)
        #expect(failuresOnly)
    }
}
