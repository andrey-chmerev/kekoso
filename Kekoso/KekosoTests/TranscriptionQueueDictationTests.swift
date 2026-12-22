//
//  TranscriptionQueueDictationTests.swift
//  KekosoTests
//

import AVFoundation
import Foundation
import Testing
@testable import Kekoso

/// Реакция `TranscriptionQueue` на диктовку (Task 27, R10, R32, AC10) — отдельным файлом
/// от `TranscriptionQueueTests`: тот `struct` уже стоял вплотную к лимитам swiftlint
/// (`type_body_length`/`file_length`), и эти сценарии не влезали без нарушения. Чистое
/// правило, которым очередь руководствуется, — `DictationQueueActionTests`.
///
/// Ни очередь, ни эти тесты не заводят отдельного булева флага паузы: остановка активной
/// задачи идёт тем же `runningTask?.cancel()`, что и обычная отмена пользователем. А вот
/// причину остановки очередь **записывает в момент действия** (`TranscriptionQueue.stopReason`),
/// а не восстанавливает потом чтением `AppState.recordingState`: между `cancel()` и перехватом
/// `CancellationError` лежит граница `await`, и состояние диктовки успевает смениться (REV-1).
@Suite("Диктовка приостанавливает очередь (TranscriptionQueue ↔ AppState)")
struct TranscriptionQueueDictationTests {
    private func makeScratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranscriptionQueueDictationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Короткий валидный несжатый аудиофайл — тем же приёмом, что в `TranscriptionQueueTests`:
    /// `MediaProbe` реальная, ей нужен файл, который она реально откроет.
    private func writeAudioFixture(at url: URL) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) else {
            Issue.record("не удалось собрать формат фикстуры")
            return
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frameCount = AVAudioFrameCount(44_100 * 0.05)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            Issue.record("не удалось собрать буфер фикстуры")
            return
        }
        buffer.frameLength = frameCount
        if let data = buffer.floatChannelData?[0] {
            for frame in 0..<Int(frameCount) {
                data[frame] = Float(sin(Double(frame) * 0.05)) * 0.4
            }
        }
        try file.write(from: buffer)
    }

    private func makeQueue(directory: URL, transcriber: FileTranscribing, appState: AppState) -> TranscriptionQueue {
        TranscriptionQueue(
            transcriber: transcriber,
            transcriptStore: FileTranscriptStore(fileURL: directory.appendingPathComponent("transcripts.jsonl")),
            queueStore: TranscriptionQueueStore(fileURL: directory.appendingPathComponent("queue.json")),
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media")),
            appState: appState
        )
    }

    /// Опрашивает условие вместо фиксированной задержки — тот же приём, что в
    /// `TranscriptionQueueTests.waitUntil`.
    /// Ждёт условие и по умолчанию **проваливает тест**, если оно так и не наступило.
    ///
    /// Молчаливый выход по таймауту (как было) хуже, чем провал: тест шёл дальше с
    /// невыполненным условием и падал позже, на совсем другой проверке — «файла нет» вместо
    /// «задача не дошла до нужного состояния». Под общим прогоном, где сьютов сотня, прежние
    /// две-три секунды перестали быть надёжным запасом, и сьют флейкал именно так.
    ///
    /// Таймаут щедрый намеренно: он страховка от зависания, а не мера скорости. Тест, который
    /// уложился, не ждёт ни одной лишней миллисекунды — цикл выходит по условию.
    ///
    /// `mustHappen: false` — обратная роль той же функции: подождать и убедиться, что событие
    /// НЕ произошло (задача не стартовала под диктовку). Там таймаут короткий и его истечение
    /// и есть ожидаемый исход, поэтому провала быть не должно.
    private func waitUntil(
        // 25, как у общего `waitUntil` в `TranscriptionQueueTestSupport`: под полным
        // прогоном (двести с лишним сьютов параллельно) десяти секунд задаче очереди
        // хватало не всегда, и сьют падал по таймауту, а не по существу.
        timeout: TimeInterval = 25,
        mustHappen: Bool = true,
        _ description: String = "условие",
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 3_000_000)
        }
        if mustHappen, !condition() {
            Issue.record(
                "\(description) не наступило за \(timeout) с — дальше тест проверял бы не то, что задумано",
                sourceLocation: sourceLocation
            )
        }
    }

    @Test("диктовка приостанавливает активную задачу немедленно, не дожидаясь её конца (Task 27, R32)")
    func dictationPausesActiveJobWithoutWaiting() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("long.caf")
        try writeAudioFixture(at: url)
        // Гейт не открыт нигде в тесте — если бы диктовка ждала конца задачи, тест не
        // уложился бы в таймаут `waitUntil` ниже, сколько бы он ни был.
        let gate = DictationGate()
        let appState = AppState()
        let queue = makeQueue(directory: directory, transcriber: GatedTranscriber(gate: gate), appState: appState)

        guard let job = queue.enqueue(.file(url)) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == job.id }?.state.isActive == true }

        appState.recordingState = .recording

        await waitUntil { queue.jobs.first { $0.id == job.id }?.state == .waiting }
        #expect(
            queue.jobs.first { $0.id == job.id }?.state == .waiting,
            "пауза — не отмена: активная задача не должна пропасть или застрять в .cancelled"
        )
    }

    @Test("диктовка ведёт себя одинаково при пустой и при ждущей очереди — резюме доводит задачу до конца (Task 27)")
    func dictationBehavesTheSameRegardlessOfQueueStateAndResumesAfterwards() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("waiting.caf")
        try writeAudioFixture(at: url)
        let appState = AppState()
        let queue = makeQueue(directory: directory, transcriber: GatedTranscriber(), appState: appState)

        // Диктовка уже идёт, когда в очереди ещё вообще ничего нет (Done: поведение не должно
        // зависеть от того, что происходило в очереди раньше, — пустая она, ждущая или активная).
        appState.recordingState = .recording

        guard let job = queue.enqueue(.file(url)) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil(timeout: 0.3, mustHappen: false) { queue.jobs.first { $0.id == job.id }?.state != .waiting }
        #expect(queue.jobs.first { $0.id == job.id }?.state == .waiting, "новая задача не стартует под диктовку")

        appState.recordingState = .idle
        await waitUntil(timeout: 15) { queue.jobs.first { $0.id == job.id }?.state == .done }
        #expect(queue.jobs.first { $0.id == job.id }?.state == .done)
    }

    @Test("короткая диктовка, закончившаяся до перехвата отмены, не превращает паузу в отмену (REV-1)")
    func shortDictationEndingBeforeCancellationIsCaughtDoesNotCancelTheJob() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("short-dictation.caf")
        try writeAudioFixture(at: url)
        let appState = AppState()
        let queue = makeQueue(directory: directory, transcriber: GatedTranscriber(), appState: appState)

        guard let job = queue.enqueue(.file(url)) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == job.id }?.state.isActive == true }

        // Обе смены состояния — подряд, пока `run(_:)` ещё висит на точке приостановки: так
        // диктовка гарантированно заканчивается раньше, чем отмена доходит до `catch`.
        // Раньше `catch` читал `recordingState` именно в этот момент, видел `.idle` и делал
        // вывод «отменил пользователь» — задача молча выпадала из очереди навсегда.
        appState.recordingState = .recording
        appState.recordingState = .idle

        await waitUntil(timeout: 15) { queue.jobs.first { $0.id == job.id }?.state == .done }
        let state = queue.jobs.first { $0.id == job.id }?.state
        #expect(state != .cancelled, "задачу никто не отменял — пауза не должна становиться отменой")
        #expect(state == .done, "после короткой диктовки задача обязана доехать сама")
    }

    @Test("отмена пользователем не становится паузой, если диктовка началась следом (REV-1)")
    func userCancellationIsNotMistakenForDictationPause() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("user-cancel.caf")
        try writeAudioFixture(at: url)
        let appState = AppState()
        let queue = makeQueue(directory: directory, transcriber: GatedTranscriber(), appState: appState)

        guard let job = queue.enqueue(.file(url)) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == job.id }?.state.isActive == true }

        // Пользователь отменил задачу, и сразу после этого начал диктовать — до того, как
        // отмена дошла до `catch`. Раньше `catch` видел `.recording` и трактовал явную
        // отмену как паузу: задача воскресала после диктовки.
        queue.cancel(job.id)
        appState.recordingState = .recording

        await waitUntil(timeout: 15) { queue.jobs.first { $0.id == job.id }?.state == .cancelled }
        #expect(
            queue.jobs.first { $0.id == job.id }?.state == .cancelled,
            "отмена пользователя не должна подменяться паузой"
        )

        appState.recordingState = .idle
        await waitUntil(timeout: 0.5, mustHappen: false) { queue.jobs.first { $0.id == job.id }?.state != .cancelled }
        #expect(
            queue.jobs.first { $0.id == job.id }?.state == .cancelled,
            "отменённая задача не должна воскресать после диктовки"
        )
    }

    @Test("отмена приостановленной задачи убирает её временные файлы (REV-2, R31)")
    func cancellingAPausedJobCleansItsTemporaryFiles() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("paused-then-cancelled.caf")
        try writeAudioFixture(at: url)
        let mediaRoot = directory.appendingPathComponent("tmp-media")
        let mediaStorage = TemporaryMediaStorage(baseDirectory: mediaRoot)
        let appState = AppState()
        let queue = TranscriptionQueue(
            transcriber: GatedTranscriber(gate: DictationGate()),
            transcriptStore: FileTranscriptStore(fileURL: directory.appendingPathComponent("transcripts.jsonl")),
            queueStore: TranscriptionQueueStore(fileURL: directory.appendingPathComponent("queue.json")),
            mediaStorage: mediaStorage,
            appState: appState
        )

        guard let job = queue.enqueue(.file(url)) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == job.id }?.state.isActive == true }

        // Задача держит временный файл — так же, как держала бы скачанную дорожку ссылки.
        let jobDirectory = try mediaStorage.directory(for: job.id)
        let leftover = jobDirectory.appendingPathComponent("audio.m4a")
        try Data("временный файл задачи".utf8).write(to: leftover)

        // Пауза ради диктовки возвращает задачу в .waiting, файлы при этом сохраняются.
        appState.recordingState = .recording
        await waitUntil { queue.jobs.first { $0.id == job.id }?.state == .waiting }
        #expect(FileManager.default.fileExists(atPath: leftover.path), "пауза файлы не убирает")

        // А отмена — терминальное состояние, и файлы обязаны уйти (R31).
        //
        // Исчезновения файла тест ждёт, а не требует мгновенно: уборка — побочный эффект
        // отмены, и очередь нигде не обещает сделать её синхронно, до возврата из `cancel`.
        // Мгновенная проверка держалась на том, что под лёгким прогоном успевала выиграть
        // гонку; под общим (сотня сьютов на одном главном акторе) она проигрывала её примерно
        // через раз — и сьют флейкал. Проверяется тот же факт, просто без гонки.
        queue.cancel(job.id)
        #expect(queue.jobs.first { $0.id == job.id }?.state == .cancelled)
        await waitUntil("уборка временных файлов отменённой задачи") {
            !FileManager.default.fileExists(atPath: leftover.path)
        }
        #expect(
            !FileManager.default.fileExists(atPath: leftover.path),
            "отменённая задача не должна оставлять временные файлы на диске"
        )
    }
}

// MARK: - Вспомогательное

private extension JobState {
    var isActive: Bool {
        switch self {
        case .preparing, .running: return true
        case .waiting, .done, .failed, .cancelled: return false
        }
    }
}

/// Держит распознавание на паузе, пока тест не вызовет `open()` — тот же приём, что
/// `TranscriptionQueueTests.Gate`, отдельным типом ради изоляции файлов (см. заголовок).
private actor DictationGate {
    private(set) var opened = false
    func open() { opened = true }
}

/// Минимальный `FileTranscribing`: без гейта завершается сразу, с гейтом — ждёт `open()`,
/// проверяя отмену `Task` каждые 4 мс, тем же циклом, что `GatedFakeTranscriber`. Прогресс
/// нарочно не репортится (в отличие от `GatedFakeTranscriber`): `TranscriptionQueue.run(_:)`
/// применяет его через отдельный несвязанный `Task`, и без паузы между вызовом и возвратом
/// он гоняется с `finish(_:)` за тем, кто первый спишет состояние, — эти тесты проверяют
/// паузу/резюме, а не прогресс, поэтому гонки, до которых им дела нет, лучше не заводить.
private final class GatedTranscriber: FileTranscribing, @unchecked Sendable {
    let gate: DictationGate?

    init(gate: DictationGate? = nil) {
        self.gate = gate
    }

    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript {
        if let gate {
            while await !gate.opened {
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds: 4_000_000)
            }
        }
        try Task.checkCancellation()
        return Transcript(text: "стенограмма", segments: [])
    }
}
