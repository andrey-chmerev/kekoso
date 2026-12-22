//
//  TranscribeCommandsTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты чистой логики команд раздела `Transcribe` в строке меню (`TranscribeCommandsLogic`,
/// R3): активность «Cancel Transcription»/«Export as …» при разных состояниях очереди — пустой,
/// с активной задачей, с готовой задачей — и заголовки пунктов выгрузки.
///
/// Сами `Commands` (`TranscribeCommands`) не тестируются напрямую — SwiftUI не даёт юнит-тесту
/// заглянуть в настоящий `NSMenu` строки меню, тот же разрыв, что у любой другой `Commands`-сцены
/// в этом проекте (см. doc-комментарий `TranscribeCommandsLogic`).
@Suite("Команды раздела Transcribe (TranscribeCommandsLogic)")
struct TranscribeCommandsTests {
    // MARK: - Cancel Transcription

    @Test("пустая очередь — «Cancel Transcription» неактивна")
    func emptyQueueDisablesCancel() {
        #expect(!TranscribeCommandsLogic.isCancelEnabled(jobs: []))
        #expect(TranscribeCommandsLogic.cancellableJob(in: []) == nil)
    }

    @Test("очередь только с терминальными задачами — «Cancel Transcription» неактивна")
    func onlyTerminalJobsDisableCancel() {
        let jobs = [
            makeJob(state: .done),
            makeJob(state: .failed("boom")),
            makeJob(state: .cancelled)
        ]

        #expect(!TranscribeCommandsLogic.isCancelEnabled(jobs: jobs))
        #expect(TranscribeCommandsLogic.cancellableJob(in: jobs) == nil)
    }

    @Test("задача на активной фазе — «Cancel Transcription» активна")
    func activeJobEnablesCancel() {
        for state: JobState in [.waiting, .preparing(0.2), .running(0.6)] {
            let jobs = [makeJob(state: state)]

            #expect(TranscribeCommandsLogic.isCancelEnabled(jobs: jobs), "\(state) должно включать команду")
        }
    }

    @Test("«Cancel Transcription» берёт первую по порядку постановки активную задачу")
    func cancelTargetsFirstActiveJobInQueueOrder() throws {
        let done = makeJob(state: .done)
        let firstActive = makeJob(state: .waiting)
        let secondActive = makeJob(state: .running(0.3))
        let jobs = [done, firstActive, secondActive]

        let target = try #require(TranscribeCommandsLogic.cancellableJob(in: jobs))
        #expect(target.id == firstActive.id)
    }

    // MARK: - Export as …

    @Test("пустая очередь — «Export as …» неактивна")
    func emptyQueueDisablesExport() {
        #expect(!TranscribeCommandsLogic.isExportEnabled(jobs: []))
        #expect(TranscribeCommandsLogic.exportableJob(in: []) == nil)
    }

    @Test("очередь без готовых задач — «Export as …» неактивна")
    func noDoneJobsDisableExport() {
        let jobs = [
            makeJob(state: .waiting),
            makeJob(state: .running(0.5)),
            makeJob(state: .failed("boom")),
            makeJob(state: .cancelled)
        ]

        #expect(!TranscribeCommandsLogic.isExportEnabled(jobs: jobs))
        #expect(TranscribeCommandsLogic.exportableJob(in: jobs) == nil)
    }

    @Test("готовая задача — «Export as …» активна")
    func doneJobEnablesExport() {
        let jobs = [makeJob(state: .done)]

        #expect(TranscribeCommandsLogic.isExportEnabled(jobs: jobs))
    }

    @Test("«Export as …» берёт последнюю по порядку постановки готовую задачу")
    func exportTargetsLastDoneJobInQueueOrder() throws {
        let firstDone = makeJob(state: .done)
        let stillRunning = makeJob(state: .running(0.4))
        let lastDone = makeJob(state: .done)
        let jobs = [firstDone, stillRunning, lastDone]

        let target = try #require(TranscribeCommandsLogic.exportableJob(in: jobs))
        #expect(target.id == lastDone.id)
    }

    // MARK: - Заголовки пунктов выгрузки

    @Test("заголовок пункта выгрузки — глагол в title case с форматом в верхнем регистре")
    func exportTitleIsVerbInTitleCaseWithUppercasedFormat() {
        #expect(TranscribeCommandsLogic.exportTitle(for: .txt) == "Export as TXT")
        #expect(TranscribeCommandsLogic.exportTitle(for: .srt) == "Export as SRT")
        #expect(TranscribeCommandsLogic.exportTitle(for: .vtt) == "Export as VTT")
    }

    // MARK: - Помощники

    private func makeJob(state: JobState) -> TranscriptionJob {
        TranscriptionJob(source: .file(URL(fileURLWithPath: "/tmp/podcast.mp3")), state: state)
    }
}
