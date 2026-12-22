//
//  TranscriptionQueueTests.swift
//  KekosoTests
//

import AVFoundation
import Foundation
import Testing
@testable import Kekoso

/// Тесты исполнителя очереди (`TranscriptionQueue`) — строгая последовательность, двухфазный
/// прогресс, отмена через `Task`-хендл, персистентность (R7, R8, R9, R11, AC8, AC9, AC11, AC13).
///
/// `FileTranscribing` — единственная подставная зависимость (`GatedFakeTranscriber`): живой
/// модели `KekosoTests` не линкует (см. `FileTranscribingTests`). `MediaProbe` и
/// `FileTranscriptStore` — настоящие: оба работают без FluidAudio, поэтому подменять их
/// нечем и незачем — фикстуры для `MediaProbe` создаются тем же приёмом, что и в
/// `MediaProbeTests` (короткие несжатые аудиофайлы, ни один бинарник в репозиторий не кладётся).
@Suite("Исполнитель очереди (TranscriptionQueue)")
struct TranscriptionQueueTests {
    // MARK: - AC8: ровно одна задача в работе

    @Test("при пяти задачах в работе ровно одна, остальные — waiting (AC8)")
    func exactlyOneJobRunsAmongFive() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = try (0..<5).map { index -> URL in
            let url = directory.appendingPathComponent("file\(index).caf")
            try writeAudioFixture(at: url)
            return url
        }
        let gate = Gate()
        let transcriber = GatedFakeTranscriber(gates: [urls[0]: gate])
        let queue = makeEnvironment(directory: directory, transcriber: transcriber).queue

        for url in urls {
            #expect(queue.enqueue(.file(url)) != nil)
        }

        await waitUntil { queue.jobs[0].state.isActive }

        #expect(queue.jobs[0].state.isActive)
        #expect(queue.jobs[1...].allSatisfy { $0.state == .waiting })

        await gate.open()
        await waitUntil(timeout: 20) { queue.jobs.allSatisfy { $0.state == .done } }
        #expect(queue.jobs.allSatisfy { $0.state == .done })
    }

    // MARK: - AC9: отмена

    @Test("отмена активной задачи переводит её в cancelled и продвигает очередь дальше (AC9)")
    func cancellingActiveJobMovesQueueForward() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("first.caf")
        let secondURL = directory.appendingPathComponent("second.caf")
        try writeAudioFixture(at: firstURL)
        try writeAudioFixture(at: secondURL)
        let gate = Gate()
        let transcriber = GatedFakeTranscriber(gates: [firstURL: gate])
        let queue = makeEnvironment(directory: directory, transcriber: transcriber).queue

        guard let first = queue.enqueue(.file(firstURL)), let second = queue.enqueue(.file(secondURL)) else {
            Issue.record("дубль не ожидался")
            return
        }

        await waitUntil { queue.jobs.first { $0.id == first.id }?.state.isActive == true }

        queue.cancel(first.id)

        await waitUntil { queue.jobs.first { $0.id == first.id }?.state == .cancelled }
        #expect(queue.jobs.first { $0.id == first.id }?.state == .cancelled)

        await waitUntil { queue.jobs.first { $0.id == second.id }?.state != .waiting }
        #expect(queue.jobs.first { $0.id == second.id }?.state != .waiting)
    }

    @Test("отмена ожидающей задачи не трогает Task активной — переводит её в cancelled напрямую")
    func cancellingWaitingJobDoesNotTouchActiveOne() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("first.caf")
        let secondURL = directory.appendingPathComponent("second.caf")
        try writeAudioFixture(at: firstURL)
        try writeAudioFixture(at: secondURL)
        let gate = Gate()
        let transcriber = GatedFakeTranscriber(gates: [firstURL: gate])
        let queue = makeEnvironment(directory: directory, transcriber: transcriber).queue

        guard let first = queue.enqueue(.file(firstURL)), let second = queue.enqueue(.file(secondURL)) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == first.id }?.state.isActive == true }

        queue.cancel(second.id)

        #expect(queue.jobs.first { $0.id == second.id }?.state == .cancelled)
        #expect(queue.jobs.first { $0.id == first.id }?.state.isActive == true)

        await gate.open()
        await waitUntil(timeout: 15) { queue.jobs.first { $0.id == first.id }?.state == .done }
        #expect(queue.jobs.first { $0.id == first.id }?.state == .done)
    }

    // MARK: - AC13: прогресс не замирает

    @Test("прогресс двухфазный и не замирает у короткого и у длинного файла (AC13, R9)")
    func progressAdvancesForShortAndLongFiles() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let shortURL = directory.appendingPathComponent("short.caf")
        let longURL = directory.appendingPathComponent("long.caf")
        try writeAudioFixture(at: shortURL, duration: 0.02)
        try writeAudioFixture(at: longURL, duration: 0.5)
        let transcriber = GatedFakeTranscriber(chunkCount: 6)
        let queue = makeEnvironment(directory: directory, transcriber: transcriber).queue

        guard let shortJob = queue.enqueue(.file(shortURL)) else {
            Issue.record("дубль не ожидался")
            return
        }
        let observedShort = await collectRunningProgress(for: shortJob.id, in: queue)
        await waitUntil(timeout: 15) { queue.jobs.first { $0.id == shortJob.id }?.state == .done }

        guard let longJob = queue.enqueue(.file(longURL)) else {
            Issue.record("дубль не ожидался")
            return
        }
        let observedLong = await collectRunningProgress(for: longJob.id, in: queue)
        await waitUntil(timeout: 15) { queue.jobs.first { $0.id == longJob.id }?.state == .done }

        #expect(observedShort.count > 1)
        #expect(observedLong.count > 1)
    }

    /// Опрашивает `queue.jobs` до терминального состояния задачи, собирая все увиденные
    /// значения фазы `.running` — доказательство, что прогресс двигался, а не замер на месте.
    private func collectRunningProgress(
        for jobID: UUID,
        in queue: TranscriptionQueue,
        maxIterations: Int = 2000
    ) async -> Set<Double> {
        var seen: Set<Double> = []
        for _ in 0..<maxIterations {
            let state = queue.jobs.first { $0.id == jobID }?.state
            if case .running(let value) = state { seen.insert(value) }
            if state == .done || state == .cancelled { break }
            if case .failed = state { break }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        return seen
    }

    // MARK: - R7: ограничения на длину файла нет

    @Test("долгая задача завершается сама, без вмешательства очереди — ограничения длины файла нет (R7)")
    func longRunningJobIsNotInterruptedByTheQueueItself() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("long.caf")
        try writeAudioFixture(at: url, duration: 0.1)
        // 200 чанков — заведомо дольше, чем был бы любой правдоподобный жёсткий таймаут,
        // если бы он где-то существовал (Done: «ограничения на длину файла нет ни в одном
        // месте кода»).
        let transcriber = GatedFakeTranscriber(chunkCount: 200)
        let queue = makeEnvironment(directory: directory, transcriber: transcriber).queue

        guard let job = queue.enqueue(.file(url)) else {
            Issue.record("дубль не ожидался")
            return
        }

        await waitUntil(timeout: 20) { queue.jobs.first { $0.id == job.id }?.state == .done }

        #expect(queue.jobs.first { $0.id == job.id }?.state == .done)
    }

    // MARK: - R11 / OQ2: персистентность

    @Test("готовая и активная задачи переживают создание нового TranscriptionQueue на том же хранилище (R11)")
    func completedAndActiveJobsSurviveRestart() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let doneURL = directory.appendingPathComponent("done.caf")
        let pendingURL = directory.appendingPathComponent("pending.caf")
        try writeAudioFixture(at: doneURL)
        try writeAudioFixture(at: pendingURL)
        let queueStoreURL = directory.appendingPathComponent("transcription-queue.json")
        let transcriptStoreURL = directory.appendingPathComponent("file-transcripts.jsonl")
        let gate = Gate()
        let transcriber = GatedFakeTranscriber(gates: [pendingURL: gate])

        let mediaStorageURL = directory.appendingPathComponent("tmp-media")
        let firstQueue = TranscriptionQueue(
            transcriber: transcriber,
            transcriptStore: FileTranscriptStore(fileURL: transcriptStoreURL),
            queueStore: TranscriptionQueueStore(fileURL: queueStoreURL),
            mediaStorage: TemporaryMediaStorage(baseDirectory: mediaStorageURL)
        )
        let doneJob = firstQueue.enqueue(.file(doneURL))
        let pendingJob = firstQueue.enqueue(.file(pendingURL))
        guard let doneJob, let pendingJob else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil(timeout: 15) { firstQueue.jobs.first { $0.id == doneJob.id }?.state == .done }
        await waitUntil { firstQueue.jobs.first { $0.id == pendingJob.id }?.state.isActive == true }

        // Второй экземпляр очереди — на тех же файлах хранилища, будто приложение перезапустили.
        let secondQueue = TranscriptionQueue(
            transcriber: transcriber,
            transcriptStore: FileTranscriptStore(fileURL: transcriptStoreURL),
            queueStore: TranscriptionQueueStore(fileURL: queueStoreURL),
            mediaStorage: TemporaryMediaStorage(baseDirectory: mediaStorageURL)
        )

        #expect(secondQueue.jobs.first { $0.id == doneJob.id }?.state == .done)
        let restoredPendingState = secondQueue.jobs.first { $0.id == pendingJob.id }?.state
        #expect(restoredPendingState != nil)
        #expect(restoredPendingState != .done)
        #expect(restoredPendingState != .failed(""))
        #expect(restoredPendingState != .cancelled)

        await gate.open()
        await waitUntil(timeout: 15) { secondQueue.jobs.first { $0.id == pendingJob.id }?.state == .done }
        #expect(secondQueue.jobs.first { $0.id == pendingJob.id }?.state == .done)
    }

    @Test("задача, застигнутая в .running на диске, не остаётся вечно выполняющейся — возвращается в работу (OQ2)")
    func interruptedRunningJobIsRecoveredOnLoad() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("interrupted.caf")
        try writeAudioFixture(at: url)
        let queueStore = TranscriptionQueueStore(fileURL: directory.appendingPathComponent("transcription-queue.json"))

        // Имитация файла на диске сразу после аварийного завершения: задача была `.running`,
        // но процесс, который её вёл (и держал Task-хендл), исчез вместе с самим процессом.
        let interruptedJob = TranscriptionJob(source: .file(url), state: .running(0.4))
        queueStore.save([interruptedJob])

        let gate = Gate()
        let transcriber = GatedFakeTranscriber(gates: [url: gate])
        let transcriptStore = FileTranscriptStore(fileURL: directory.appendingPathComponent("file-transcripts.jsonl"))
        let mediaStorage = TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media"))
        let queue = TranscriptionQueue(
            transcriber: transcriber,
            transcriptStore: transcriptStore,
            queueStore: queueStore,
            mediaStorage: mediaStorage
        )

        // Сразу после загрузки задача не может остаться `.running(0.4)` — этому значению
        // неоткуда взяться, кроме как из старого файла на диске без активного Task за ним.
        #expect(queue.jobs.first?.state != .running(0.4))

        await waitUntil { queue.jobs.first?.state.isActive == true }
        #expect(queue.jobs.first?.state.isActive == true)

        await gate.open()
        await waitUntil(timeout: 15) { queue.jobs.first?.state == .done }
        #expect(queue.jobs.first?.state == .done)
    }

    // MARK: - Дубли

    @Test("повторная постановка того же файла возвращает nil и не добавляет дубль")
    func duplicateEnqueueReturnsNil() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("dup.caf")
        try writeAudioFixture(at: url)
        let queue = makeEnvironment(directory: directory, transcriber: GatedFakeTranscriber()).queue

        #expect(queue.enqueue(.file(url)) != nil)
        #expect(queue.enqueue(.file(url)) == nil)
        #expect(queue.jobs.count == 1)
    }

    // MARK: - Результат сохраняется

    @Test("завершённая задача сохраняет расшифровку в FileTranscriptStore с длительностью, языком и сегментами")
    func finishedJobPersistsTranscriptRecord() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("result.caf")
        try writeAudioFixture(at: url, duration: 0.3)
        let environment = makeEnvironment(directory: directory, transcriber: GatedFakeTranscriber(chunkCount: 2))
        let queue = environment.queue

        guard let job = queue.enqueue(.file(url), language: .russian) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil(timeout: 15) { queue.jobs.first { $0.id == job.id }?.state == .done }

        let records = try environment.transcriptStore.readAll()
        #expect(records.count == 1)
        #expect(records.first?.source == .file(path: url.path))
        #expect(records.first?.language == "ru")
        #expect((records.first?.duration ?? 0) > 0)
        #expect(records.first?.text.isEmpty == false)
        #expect(records.first?.segments.isEmpty == false)
    }

    // MARK: - Файл исчез, пока задача ждала своей очереди

    @Test("файл, удалённый за время ожидания в очереди, переводит задачу в failed, а не роняет очередь")
    func fileDeletedWhileWaitingFailsGracefully() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("first.caf")
        let secondURL = directory.appendingPathComponent("second.caf")
        try writeAudioFixture(at: firstURL)
        try writeAudioFixture(at: secondURL)
        let gate = Gate()
        let transcriber = GatedFakeTranscriber(gates: [firstURL: gate])
        let queue = makeEnvironment(directory: directory, transcriber: transcriber).queue

        guard let first = queue.enqueue(.file(firstURL)), let second = queue.enqueue(.file(secondURL)) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == first.id }?.state.isActive == true }
        try FileManager.default.removeItem(at: secondURL)

        await gate.open()
        await waitUntil(timeout: 15) {
            if case .failed = queue.jobs.first(where: { $0.id == second.id })?.state { return true }
            return false
        }

        guard case .failed(let reason) = queue.jobs.first(where: { $0.id == second.id })?.state else {
            Issue.record("ожидался .failed")
            return
        }
        #expect(!reason.isEmpty)
        #expect(queue.jobs.first { $0.id == first.id }?.state == .done)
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

// MARK: - Подставной FileTranscribing с управляемой паузой

/// Держит распознавание конкретного файла на паузе, пока тест не вызовет `open()` — даёт
/// детерминированно поймать очередь в момент «эта задача выполняется, остальные ждут»
/// (AC8) без гонок по времени.
private actor Gate {
    private(set) var opened = false
    func open() { opened = true }
}

/// Реализация `FileTranscribing`, управляемая тестом: чанки с прогрессом, как в
/// `FileTranscribingTests.FakeFileTranscriber`, и опциональная пауза по `url` после них.
/// Пауза реализована циклом с `Task.sleep`, а не `CheckedContinuation` — `Task.sleep` сам
/// бросает `CancellationError` при отмене `Task`, поэтому `cancel()` очереди останавливает
/// ожидание без ручной проводки отмены через continuation.
private final class GatedFakeTranscriber: FileTranscribing, @unchecked Sendable {
    let gates: [URL: Gate]
    let chunkCount: Int

    init(gates: [URL: Gate] = [:], chunkCount: Int = 3) {
        self.gates = gates
        self.chunkCount = chunkCount
    }

    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript {
        var segments: [Segment] = []
        for index in 0..<chunkCount {
            try Task.checkCancellation()
            let start = TimeInterval(index)
            segments.append(Segment(text: "чанк\(index)", startTime: start, endTime: start + 1))
            progress(Double(index + 1) / Double(chunkCount))
            try await Task.sleep(nanoseconds: 4_000_000)
        }
        if let gate = gates[url] {
            while await !gate.opened {
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds: 4_000_000)
            }
        }
        try Task.checkCancellation()
        return Transcript(text: segments.map(\.text).joined(separator: " "), segments: segments)
    }
}
