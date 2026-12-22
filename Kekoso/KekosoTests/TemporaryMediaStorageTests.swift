//
//  TemporaryMediaStorageTests.swift
//  KekosoTests
//

import AppKit
import AVFoundation
import Foundation
import Testing
@testable import Kekoso

/// Тесты уборки временных медиафайлов (`TemporaryMediaStorage`) и её подключения к очереди
/// (`TranscriptionQueue`) — все четыре точки жизненного цикла из Done задачи: завершение,
/// отмена, выход из приложения и подметание остатков от прошлого сеанса при запуске (R31,
/// AC28, Pitfall 24). Плюс граница уборки — она не выходит за пределы своего каталога.
///
/// `TranscriptionQueue` сам ничего не пишет в `TemporaryMediaStorage` (это делает будущий
/// disk-backed producer — FluidAudio или загрузка ссылки, Pitfall 24, R31), поэтому в тестах
/// на завершение/отмену/выход маркер временного файла кладёт сам тест через
/// `storage.directory(for: job.id)`, ровно так, как это сделал бы такой producer.
@Suite("Уборка временных медиафайлов (TemporaryMediaStorage)")
struct TemporaryMediaStorageTests {
    private enum FixtureError: Error {
        case missingTrack
    }

    // MARK: - Окружение теста

    private func makeScratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TemporaryMediaStorageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Короткий валидный несжатый аудиофайл — тот же приём, что в `TranscriptionQueueTests`:
    /// `MediaProbe` реальная, а не подставная, поэтому нужен файл, который она реально откроет.
    private func writeAudioFixture(at url: URL, duration: TimeInterval = 0.05) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) else {
            throw FixtureError.missingTrack
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frameCount = AVAudioFrameCount(44_100 * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw FixtureError.missingTrack
        }
        buffer.frameLength = frameCount
        if let data = buffer.floatChannelData?[0] {
            for frame in 0..<Int(frameCount) {
                data[frame] = Float(sin(Double(frame) * 0.05)) * 0.4
            }
        }
        try file.write(from: buffer)
    }

    /// `notificationCenter` — свой на каждую очередь теста, не общий.
    ///
    /// Тест выхода из приложения обязан послать `willTerminateNotification` сам. В общем центре
    /// его получили бы ВСЕ живые очереди прогона, и каждая подмела бы своё временное хранилище
    /// — включая файлы соседних сьютов, которые в этот момент проверяют, что пауза их
    /// сохраняет. Ровно так этот сьют и «ронял» `TranscriptionQueueDictationTests` через раз.
    private func makeQueue(
        directory: URL,
        transcriber: FileTranscribing,
        mediaStorage: TemporaryMediaStorage,
        notificationCenter: NotificationCenter = NotificationCenter()
    ) -> TranscriptionQueue {
        TranscriptionQueue(
            transcriber: transcriber,
            transcriptStore: FileTranscriptStore(fileURL: directory.appendingPathComponent("file-transcripts.jsonl")),
            queueStore: TranscriptionQueueStore(fileURL: directory.appendingPathComponent("transcription-queue.json")),
            mediaStorage: mediaStorage,
            notificationCenter: notificationCenter
        )
    }

    /// Опрашивает условие вместо фиксированной задержки — тот же приём, что в
    /// `TranscriptionQueueTests` (устойчиво к разной скорости машины).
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
        timeout: TimeInterval = 10,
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

    // MARK: - Завершение задачи

    @Test("temp-файлы задачи убираются по завершении (R31, AC28)")
    func cleansUpOnCompletion() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("file.caf")
        try writeAudioFixture(at: url)
        let mediaStorage = TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media"))
        let gate = Gate()
        let transcriber = GatedFakeTranscriber(gates: [url: gate])
        let queue = makeQueue(directory: directory, transcriber: transcriber, mediaStorage: mediaStorage)

        guard let job = queue.enqueue(.file(url)) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == job.id }?.state.isActive == true }

        // Маркер temp-файла — как если бы disk-backed producer уже успел что-то записать
        // (Pitfall 24), пока задача выполняется.
        let jobDirectory = try mediaStorage.directory(for: job.id)
        try Data("marker".utf8).write(to: jobDirectory.appendingPathComponent("marker.wav"))
        #expect(FileManager.default.fileExists(atPath: jobDirectory.path))

        await gate.open()
        await waitUntil(timeout: 15) { queue.jobs.first { $0.id == job.id }?.state == .done }

        #expect(queue.jobs.first { $0.id == job.id }?.state == .done)
        #expect(!FileManager.default.fileExists(atPath: jobDirectory.path))
    }

    // MARK: - Отмена задачи

    @Test("temp-файлы задачи убираются по отмене (R31, AC28)")
    func cleansUpOnCancellation() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("file.caf")
        try writeAudioFixture(at: url)
        let mediaStorage = TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media"))
        let gate = Gate()
        let transcriber = GatedFakeTranscriber(gates: [url: gate])
        let queue = makeQueue(directory: directory, transcriber: transcriber, mediaStorage: mediaStorage)

        guard let job = queue.enqueue(.file(url)) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == job.id }?.state.isActive == true }

        let jobDirectory = try mediaStorage.directory(for: job.id)
        try Data("marker".utf8).write(to: jobDirectory.appendingPathComponent("marker.wav"))
        #expect(FileManager.default.fileExists(atPath: jobDirectory.path))

        queue.cancel(job.id)
        await waitUntil(timeout: 15) { queue.jobs.first { $0.id == job.id }?.state == .cancelled }

        #expect(queue.jobs.first { $0.id == job.id }?.state == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: jobDirectory.path))
    }

    // MARK: - Выход из приложения

    @Test("temp-файлы всех задач убираются при выходе из приложения, даже посреди обработки (R31, AC28)")
    func cleansUpOnAppTermination() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let activeURL = directory.appendingPathComponent("active.caf")
        let waitingURL = directory.appendingPathComponent("waiting.caf")
        try writeAudioFixture(at: activeURL)
        try writeAudioFixture(at: waitingURL)
        let mediaStorage = TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media"))
        let gate = Gate()
        let transcriber = GatedFakeTranscriber(gates: [activeURL: gate])
        // Свой центр уведомлений: сигнал о выходе получит только эта очередь (см. `makeQueue`).
        let notificationCenter = NotificationCenter()
        let queue = makeQueue(
            directory: directory,
            transcriber: transcriber,
            mediaStorage: mediaStorage,
            notificationCenter: notificationCenter
        )

        guard let active = queue.enqueue(.file(activeURL)), queue.enqueue(.file(waitingURL)) != nil else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == active.id }?.state.isActive == true }

        // Маркер, будто "двухчасовой файл" (AC28) ещё обрабатывается, когда пользователь
        // выходит из приложения.
        let jobDirectory = try mediaStorage.directory(for: active.id)
        try Data("marker".utf8).write(to: jobDirectory.appendingPathComponent("marker.wav"))
        #expect(FileManager.default.fileExists(atPath: jobDirectory.path))

        // Реальный выход из приложения роняет процесс — здесь недостижимо в тесте, поэтому
        // проверяется сама подписка `TranscriptionQueue` на этот сигнал: `willTerminateNotification`
        // приходит через тот же `NotificationCenter`, что слушает очередь. Центр — свой, а не
        // общий: в общем это уведомление получили бы и очереди соседних тестов.
        notificationCenter.post(name: NSApplication.willTerminateNotification, object: nil)

        await waitUntil(timeout: 15) { !FileManager.default.fileExists(atPath: jobDirectory.path) }
        #expect(!FileManager.default.fileExists(atPath: jobDirectory.path))

        await gate.open()
    }

    // MARK: - Аварийное завершение — подметание остатков при следующем запуске

    @Test("остатки от прошлого сеанса убираются при создании TranscriptionQueue на старте (R31, AC28)")
    func sweepsStaleFilesOnLaunch() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let mediaDirectory = directory.appendingPathComponent("tmp-media")

        // Имитация остатка после аварийного завершения предыдущего сеанса: файл лежит на
        // диске напрямую, минуя `TemporaryMediaStorage` — как будто его создал процесс,
        // который затем исчез вместе с "Task"-хендлом, не успев убрать за собой.
        let staleJobDirectory = mediaDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staleJobDirectory, withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: staleJobDirectory.appendingPathComponent("stale.wav"))
        #expect(FileManager.default.fileExists(atPath: staleJobDirectory.path))

        // Новый `TranscriptionQueue` на том же каталоге — будто приложение перезапустили.
        let mediaStorage = TemporaryMediaStorage(baseDirectory: mediaDirectory)
        _ = makeQueue(directory: directory, transcriber: GatedFakeTranscriber(), mediaStorage: mediaStorage)

        #expect(!FileManager.default.fileExists(atPath: staleJobDirectory.path))
    }

    // MARK: - Граница уборки

    @Test("cleanup и cleanupAll не трогают ничего за пределами своего каталога")
    func cleanupNeverLeavesItsOwnDirectory() throws {
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let mediaDirectory = root.appendingPathComponent("tmp-media")
        let storage = TemporaryMediaStorage(baseDirectory: mediaDirectory)

        // Соседний файл и соседний каталог на том же уровне, что и `tmp-media` — граница
        // уборки, а не сам каталог хранилища.
        let siblingFile = root.appendingPathComponent("sibling.txt")
        try Data("sibling".utf8).write(to: siblingFile)
        let siblingDirectory = root.appendingPathComponent("sibling-directory", isDirectory: true)
        try FileManager.default.createDirectory(at: siblingDirectory, withIntermediateDirectories: true)
        try Data("sibling".utf8).write(to: siblingDirectory.appendingPathComponent("inside.txt"))

        let firstJobID = UUID()
        let secondJobID = UUID()
        let firstDirectory = try storage.directory(for: firstJobID)
        let secondDirectory = try storage.directory(for: secondJobID)
        try Data("first".utf8).write(to: firstDirectory.appendingPathComponent("first.wav"))
        try Data("second".utf8).write(to: secondDirectory.appendingPathComponent("second.wav"))

        // `cleanup(for:)` затрагивает только каталог своей задачи — сосед по хранилищу цел.
        storage.cleanup(for: firstJobID)
        #expect(!FileManager.default.fileExists(atPath: firstDirectory.path))
        #expect(FileManager.default.fileExists(atPath: secondDirectory.path))
        #expect(FileManager.default.fileExists(atPath: siblingFile.path))
        #expect(FileManager.default.fileExists(atPath: siblingDirectory.path))

        // `cleanupAll()` убирает всё хранилище целиком, но ничего за его пределами.
        storage.cleanupAll()
        #expect(!FileManager.default.fileExists(atPath: mediaDirectory.path))
        #expect(FileManager.default.fileExists(atPath: siblingFile.path))
        #expect(FileManager.default.fileExists(atPath: siblingDirectory.path))
        #expect(FileManager.default.fileExists(atPath: siblingDirectory.appendingPathComponent("inside.txt").path))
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

/// Держит распознавание конкретного файла на паузе, пока тест не вызовет `open()` — та же
/// реализация, что и `GatedFakeTranscriber` в `TranscriptionQueueTests` (не переиспользуется
/// напрямую — та объявлена `private` в своём файле).
private actor Gate {
    private(set) var opened = false
    func open() { opened = true }
}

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
