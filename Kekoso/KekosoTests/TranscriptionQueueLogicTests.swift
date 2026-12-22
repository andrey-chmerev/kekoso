//
//  TranscriptionQueueLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты чистой логики очереди файлов и ссылок (`TranscriptionQueueLogic`) — выбор следующей
/// задачи, обнаружение дублей и переходы `JobState` (R8, R9, R11, Task 10).
@Suite("Модель очереди и её переходы (TranscriptionQueueLogic)")
struct TranscriptionQueueLogicTests {
    private let fileA = JobSource.file(URL(fileURLWithPath: "/tmp/a.mp3"))
    private let fileB = JobSource.file(URL(fileURLWithPath: "/tmp/b.mp3"))
    private let link = JobSource.link(URL(string: "https://youtube.com/watch?v=abc")!)

    // MARK: - Выбор следующей задачи

    @Test("из пустой очереди следующая задача — nil")
    func nextJobOnEmptyQueueIsNil() {
        #expect(TranscriptionQueueLogic.nextJob(in: []) == nil)
    }

    @Test("выбирается ровно одна задача — первая по порядку со статусом waiting")
    func nextJobPicksFirstWaitingInOrder() {
        let first = TranscriptionJob(source: fileA)
        let second = TranscriptionJob(source: fileB)

        let next = TranscriptionQueueLogic.nextJob(in: [first, second])

        #expect(next?.id == first.id)
    }

    @Test("порядок сохраняется даже если первая задача уже не waiting")
    func nextJobPreservesOrderAmongRemainingWaitingJobs() {
        let first = TranscriptionJob(source: fileA, state: .running(0.5))
        let second = TranscriptionJob(source: fileB)
        let third = TranscriptionJob(source: link)

        let next = TranscriptionQueueLogic.nextJob(in: [first, second, third])

        #expect(next?.id == second.id)
    }

    @Test("отменённая задача повторно не выбирается")
    func cancelledJobIsNotPickedAgain() {
        let job = TranscriptionJob(source: fileA, state: .cancelled)

        #expect(TranscriptionQueueLogic.nextJob(in: [job]) == nil)
    }

    @Test("упавшая задача повторно не выбирается")
    func failedJobIsNotPickedAgain() {
        let job = TranscriptionJob(source: fileA, state: .failed("boom"))

        #expect(TranscriptionQueueLogic.nextJob(in: [job]) == nil)
    }

    @Test("завершённая задача повторно не выбирается")
    func doneJobIsNotPickedAgain() {
        let job = TranscriptionJob(source: fileA, state: .done)

        #expect(TranscriptionQueueLogic.nextJob(in: [job]) == nil)
    }

    @Test("среди нескольких кандидатов выбирается ровно один")
    func exactlyOneJobIsPickedAmongSeveralWaiting() {
        let jobs = [
            TranscriptionJob(source: fileA, state: .cancelled),
            TranscriptionJob(source: fileB),
            TranscriptionJob(source: link, state: .failed("x"))
        ]

        let picked = jobs.filter { $0.id == TranscriptionQueueLogic.nextJob(in: jobs)?.id }

        #expect(picked.count == 1)
        #expect(picked.first?.source == fileB)
    }

    // MARK: - Дубли

    @Test("повторная постановка того же файла распознаётся как дубль")
    func sameFileSourceIsRecognizedAsDuplicate() {
        let queued = TranscriptionJob(source: fileA)

        #expect(TranscriptionQueueLogic.isDuplicate(fileA, among: [queued]))
    }

    @Test("дубль распознаётся независимо от состояния уже стоящей в очереди задачи")
    func duplicateIsDetectedRegardlessOfExistingJobState() {
        let done = TranscriptionJob(source: fileA, state: .done)

        #expect(TranscriptionQueueLogic.isDuplicate(fileA, among: [done]))
    }

    @Test("разные источники дублем не считаются")
    func differentSourcesAreNotDuplicates() {
        let queued = TranscriptionJob(source: fileA)

        #expect(!TranscriptionQueueLogic.isDuplicate(fileB, among: [queued]))
    }

    @Test("файл и ссылка с совпадающим URL — не дубль друг друга")
    func fileAndLinkAreNeverDuplicatesOfEachOther() {
        let sameURL = URL(fileURLWithPath: "/tmp/same")
        let fileJob = TranscriptionJob(source: .file(sameURL))

        #expect(!TranscriptionQueueLogic.isDuplicate(.link(sameURL), among: [fileJob]))
    }

    @Test("пустая очередь дублей не содержит")
    func emptyQueueHasNoDuplicates() {
        #expect(!TranscriptionQueueLogic.isDuplicate(fileA, among: []))
    }

    // MARK: - Переходы состояния

    @Test("waiting переходит в preparing(0) при начале обработки")
    func waitingTransitionsToPreparingOnBegin() {
        let job = TranscriptionJob(source: fileA)

        let updated = TranscriptionQueueLogic.begin(job)

        #expect(updated.state == .preparing(0))
    }

    @Test("прогресс подготовки обновляется без смены фазы")
    func preparingProgressUpdates() {
        let job = TranscriptionJob(source: fileA, state: .preparing(0))

        let updated = TranscriptionQueueLogic.updatePreparingProgress(job, progress: 0.4)

        #expect(updated.state == .preparing(0.4))
    }

    @Test("preparing переходит в running(0) по завершении подготовки")
    func preparingTransitionsToRunning() {
        let job = TranscriptionJob(source: fileA, state: .preparing(1.0))

        let updated = TranscriptionQueueLogic.beginRunning(job)

        #expect(updated.state == .running(0))
    }

    @Test("прогресс распознавания обновляется без смены фазы")
    func runningProgressUpdates() {
        let job = TranscriptionJob(source: fileA, state: .running(0))

        let updated = TranscriptionQueueLogic.updateRunningProgress(job, progress: 0.75)

        #expect(updated.state == .running(0.75))
    }

    @Test("running переходит в done по завершении распознавания")
    func runningTransitionsToDone() {
        let job = TranscriptionJob(source: fileA, state: .running(1.0))

        let updated = TranscriptionQueueLogic.finish(job)

        #expect(updated.state == .done)
    }

    @Test("активная фаза переходит в failed с текстом причины")
    func activePhaseTransitionsToFailedWithReason() {
        let job = TranscriptionJob(source: fileA, state: .running(0.5))

        let updated = TranscriptionQueueLogic.fail(job, reason: "disk full")

        #expect(updated.state == .failed("disk full"))
    }

    @Test("активная фаза переходит в cancelled по отмене")
    func activePhaseTransitionsToCancelled() {
        let job = TranscriptionJob(source: fileA, state: .preparing(0.2))

        let updated = TranscriptionQueueLogic.cancel(job)

        #expect(updated.state == .cancelled)
    }

    @Test("переход не меняет id, источник и язык задачи")
    func transitionsPreserveIdentityFieldsOfJob() {
        let job = TranscriptionJob(source: fileA, language: .russian)

        let updated = TranscriptionQueueLogic.begin(job)

        #expect(updated.id == job.id)
        #expect(updated.source == fileA)
        #expect(updated.language == .russian)
    }

    // MARK: - Выбор языка на файл (R12, Task 25)

    @Test("по умолчанию у новой задачи язык не указан — режим Auto")
    func newJobDefaultsToAutoLanguage() {
        let job = TranscriptionJob(source: fileA)

        #expect(job.language == nil)
    }

    @Test("язык waiting-задачи меняется на конкретный")
    func setLanguageChangesWaitingJobLanguage() {
        let job = TranscriptionJob(source: fileA)

        let updated = TranscriptionQueueLogic.setLanguage(job, to: .russian)

        #expect(updated.language == .russian)
    }

    @Test("язык можно вернуть обратно в Auto")
    func setLanguageCanReturnToAuto() {
        let job = TranscriptionJob(source: fileA, language: .english)

        let updated = TranscriptionQueueLogic.setLanguage(job, to: nil)

        #expect(updated.language == nil)
    }

    @Test("смена языка не влияет на активную (не waiting) задачу")
    func setLanguageIsIgnoredForNonWaitingJob() {
        let job = TranscriptionJob(source: fileA, state: .running(0.5))

        let updated = TranscriptionQueueLogic.setLanguage(job, to: .russian)

        #expect(updated.language == nil)
        #expect(updated == job)
    }

    @Test("смена языка одной задачи не задевает язык другой задачи в очереди")
    func setLanguageIsIndependentPerJobInQueue() {
        let first = TranscriptionJob(source: fileA)
        let second = TranscriptionJob(source: fileB)

        let updatedFirst = TranscriptionQueueLogic.setLanguage(first, to: .russian)

        #expect(updatedFirst.language == .russian)
        #expect(second.language == nil)
    }

    // MARK: - Удаление строк

    @Test("терминальность: done, failed и cancelled — завершено, остальные — нет")
    func terminalStatesAreDoneFailedAndCancelled() {
        #expect(TranscriptionQueueLogic.isTerminal(.done))
        #expect(TranscriptionQueueLogic.isTerminal(.failed("boom")))
        #expect(TranscriptionQueueLogic.isTerminal(.cancelled))
        #expect(!TranscriptionQueueLogic.isTerminal(.waiting))
        #expect(!TranscriptionQueueLogic.isTerminal(.preparing(0.5)))
        #expect(!TranscriptionQueueLogic.isTerminal(.running(0.5)))
    }

    @Test("завершённая строка убирается из списка")
    func finishedJobIsRemoved() {
        let done = TranscriptionJob(source: fileA, state: .done)
        let waiting = TranscriptionJob(source: fileB)

        let remaining = TranscriptionQueueLogic.removing(done.id, from: [done, waiting])

        #expect(remaining.map(\.id) == [waiting.id])
    }

    @Test("упавшая строка убирается — ради неё кнопка и заводилась")
    func failedJobIsRemoved() {
        let failed = TranscriptionJob(source: fileA, state: .failed("This file format is not supported."))

        let remaining = TranscriptionQueueLogic.removing(failed.id, from: [failed])

        #expect(remaining.isEmpty)
    }

    @Test("идущая и ждущая строки удалением не трогаются — у них есть Cancel")
    func activeAndWaitingJobsAreNotRemoved() {
        let running = TranscriptionJob(source: fileA, state: .running(0.5))
        let waiting = TranscriptionJob(source: fileB)

        #expect(TranscriptionQueueLogic.removing(running.id, from: [running, waiting]) == [running, waiting])
        #expect(TranscriptionQueueLogic.removing(waiting.id, from: [running, waiting]) == [running, waiting])
    }

    @Test("удаление одной строки не задевает остальные и сохраняет порядок")
    func removingOneJobKeepsTheRestInOrder() {
        let first = TranscriptionJob(source: fileA, state: .done)
        let second = TranscriptionJob(source: fileB, state: .done)
        let third = TranscriptionJob(source: link, state: .waiting)

        let remaining = TranscriptionQueueLogic.removing(second.id, from: [first, second, third])

        #expect(remaining.map(\.id) == [first.id, third.id])
    }

    @Test("удаление по неизвестному id ничего не меняет")
    func removingUnknownIDChangesNothing() {
        let job = TranscriptionJob(source: fileA, state: .done)

        #expect(TranscriptionQueueLogic.removing(UUID(), from: [job]) == [job])
    }

    @Test("очистка убирает все завершённые строки разом, активные оставляет")
    func clearingFinishedRemovesAllTerminalJobs() {
        let done = TranscriptionJob(source: fileA, state: .done)
        let failed = TranscriptionJob(source: fileB, state: .failed("boom"))
        let cancelled = TranscriptionJob(source: link, state: .cancelled)
        let running = TranscriptionJob(source: fileA, state: .running(0.3))
        let waiting = TranscriptionJob(source: fileB)

        let remaining = TranscriptionQueueLogic.removingFinished(
            from: [done, failed, running, cancelled, waiting]
        )

        #expect(remaining.map(\.id) == [running.id, waiting.id])
    }

    @Test("счётчик завершённых считает только терминальные строки")
    func finishedCountCountsOnlyTerminalJobs() {
        let jobs = [
            TranscriptionJob(source: fileA, state: .done),
            TranscriptionJob(source: fileB, state: .failed("boom")),
            TranscriptionJob(source: link, state: .running(0.3)),
            TranscriptionJob(source: fileA, state: .waiting)
        ]

        #expect(TranscriptionQueueLogic.finishedCount(in: jobs) == 2)
        #expect(TranscriptionQueueLogic.finishedCount(in: []) == 0)
    }
}
