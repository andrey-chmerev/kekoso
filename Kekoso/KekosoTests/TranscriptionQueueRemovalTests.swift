//
//  TranscriptionQueueRemovalTests.swift
//  KekosoTests
//

import AVFoundation
import Foundation
import Testing
@testable import Kekoso

/// Тесты удаления строк очереди (`TranscriptionQueue.remove`, `removeFinished`): что удаление
/// доходит до диска и переживает перезапуск, и что идущую задачу очистка не задевает.
///
/// Отдельный файл, а не блок в `TranscriptionQueueTests`: тот уже держится на верхней границе
/// базового долга swiftlint по длине. Хелперы окружения продублированы намеренно и по той же
/// причине, что фикстуры `MediaProbe` дублируются между сьютами (см. doc-комментарий
/// `TranscriptionQueueTests`) — они `private` в своём файле, а общий тестовый хелпер ради двух
/// тестов заводить дороже, чем повторить пятнадцать строк.
@Suite("Удаление строк очереди (TranscriptionQueue)")
struct TranscriptionQueueRemovalTests {
    private enum FixtureError: Error {
        case missingTrack
    }

    private func makeScratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranscriptionQueueRemovalTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Короткий валидный несжатый файл — `MediaProbe` в очереди настоящая и откроет его.
    private func writeAudioFixture(at url: URL, duration: TimeInterval = 0.05) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) else {
            throw FixtureError.missingTrack
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frameCount = AVAudioFrameCount(duration * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw FixtureError.missingTrack
        }
        buffer.frameLength = frameCount
        try file.write(from: buffer)
    }

    /// Ждёт условие вместо фиксированной паузы — тем же приёмом, что `TranscriptionQueueTests`.
    private func waitUntil(
        // 25, как у общего `waitUntil` в `TranscriptionQueueTestSupport`: под полным
        // прогоном (двести с лишним сьютов параллельно) десяти секунд задаче очереди
        // хватало не всегда, и сьют падал по таймауту, а не по существу.
        timeout: TimeInterval = 25,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 3_000_000)
        }
        if !condition() {
            Issue.record("условие не наступило за \(timeout) с", sourceLocation: sourceLocation)
        }
    }

    @Test("удалённая строка не возвращается после перезапуска")
    func removedRowDoesNotComeBackAfterRestart() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let queueStoreURL = directory.appendingPathComponent("transcription-queue.json")
        let queueStore = TranscriptionQueueStore(fileURL: queueStoreURL)

        // Строка мусора из отслеживаемой папки — ровно тот случай, ради которого удаление и
        // заводилось: файл чужого формата, упавший с отказом ещё до этой правки наблюдателя.
        let junk = TranscriptionJob(
            source: .file(URL(fileURLWithPath: "/tmp/screenshot.png")),
            state: .failed("This file format is not supported.")
        )
        queueStore.save([junk])

        let queue = TranscriptionQueue(
            transcriber: HangingTranscriber(),
            transcriptStore: FileTranscriptStore(fileURL: directory.appendingPathComponent("t.jsonl")),
            queueStore: queueStore,
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media"))
        )
        #expect(queue.jobs.count == 1)

        queue.remove(junk.id)

        #expect(queue.jobs.isEmpty)
        // Второй запуск читает то же хранилище — без записи на диск строка вернулась бы.
        #expect(TranscriptionQueueStore(fileURL: queueStoreURL).load().isEmpty)
    }

    @Test("очистка убирает все завершённые строки, идущую задачу не трогает")
    func clearFinishedKeepsTheRunningJob() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("running.caf")
        try writeAudioFixture(at: url)
        let queueStoreURL = directory.appendingPathComponent("transcription-queue.json")
        let queueStore = TranscriptionQueueStore(fileURL: queueStoreURL)

        let finished = [
            TranscriptionJob(source: .file(URL(fileURLWithPath: "/tmp/a.png")), state: .failed("boom")),
            TranscriptionJob(source: .file(URL(fileURLWithPath: "/tmp/b.mp3")), state: .done),
            TranscriptionJob(source: .file(URL(fileURLWithPath: "/tmp/c.mp3")), state: .cancelled)
        ]
        queueStore.save(finished)

        let queue = TranscriptionQueue(
            transcriber: HangingTranscriber(),
            transcriptStore: FileTranscriptStore(fileURL: directory.appendingPathComponent("t.jsonl")),
            queueStore: queueStore,
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media"))
        )
        let running = try #require(queue.enqueue(.file(url)))
        await waitUntil { queue.jobs.first(where: { $0.id == running.id })?.state.isInProgress == true }

        queue.removeFinished()

        #expect(queue.jobs.map(\.id) == [running.id])
        #expect(TranscriptionQueueStore(fileURL: queueStoreURL).load().map(\.id) == [running.id])

        // Явная отмена, чтобы висящий распознаватель не пережил тест.
        queue.cancel(running.id)
    }
}

/// Распознаватель, который не заканчивает работу сам: держит задачу активной, пока тест не
/// отменит её или не завершится сам тест. `Task.sleep` бросает `CancellationError` при отмене,
/// поэтому отдельной проводки отмены не нужно.
private final class HangingTranscriber: FileTranscribing, @unchecked Sendable {
    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript {
        progress(0.3)
        while true {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 4_000_000)
        }
    }
}
