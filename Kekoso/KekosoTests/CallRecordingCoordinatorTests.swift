//
//  CallRecordingCoordinatorTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты проводки записи созвона: координатор с подставным захватом и **настоящим**
/// `RecordingStore` на временном каталоге.
///
/// Появились по находке ревью REV-7. `CallRecordingLogic` и `RecordingStore` были покрыты каждый
/// сам по себе, и оба зелёные — а связь между ними не проверял никто. Именно там жил дефект,
/// из-за которого аудио оставалось в одной папке, а описание записи уезжало в другую: «Show in
/// Finder» открывал пустоту, удаление не уносило звук, повторное распознавание не находило
/// дорожек. Тесты прошли 2162 штуки на сломанной фиче — этот класс дефектов ловится только
/// проверкой шва.
@MainActor
@Suite("Проводка записи созвона (CallRecordingCoordinator)")
struct CallRecordingCoordinatorTests {
    // MARK: - Подставной захват

    /// Захват, который ничего не пишет, но честно отвечает на контракт: запоминает, какой
    /// идентификатор и какие пути дорожек ему дали.
    private final class StubCapture: SystemAudioCapture, @unchecked Sendable {
        var microphoneDeviceUID: String?
        var onSystemAudioSilent: (() -> Void)?
        var onSystemAudioResumed: (() -> Void)?
        var onTrackLost: ((RecordingTrack) -> Void)?
        var onCaptureBegan: ((TimeInterval) -> Void)?
        var onStorageExhausted: (() -> Void)?
        var onUnexpectedFinish: ((String) -> Void)?
        var levelProvider: () -> Float = { 0 }
        private(set) var isRecording = false

        /// Что захвату сказали писать.
        private(set) var startedID: UUID?
        private(set) var trackURLs: [RecordingTrack: URL] = [:]

        /// Чем ответит `stop()`. `nil` воспроизводит захват, который уже завершился сам.
        var stopResult: CallRecordingResult??
        var duration: TimeInterval = 60

        func start(id: UUID, trackURL: @escaping (RecordingTrack) -> URL) throws -> CallRecordingSession {
            startedID = id
            trackURLs = Dictionary(uniqueKeysWithValues: RecordingTrack.allCases.map { ($0, trackURL($0)) })
            isRecording = true

            // Файлы дорожек создаёт настоящий захват; здесь — их подобие, чтобы проверять,
            // что удаление записи уносит именно эти файлы.
            for url in trackURLs.values {
                try? Data("fake audio".utf8).write(to: url)
            }

            return CallRecordingSession(
                id: id,
                startedAt: Date(timeIntervalSince1970: 1_756_400_000),
                layout: AggregateChannelLayout(
                    systemChannelOffset: 0,
                    systemChannelCount: 2,
                    microphoneChannelOffset: 2,
                    microphoneChannelCount: 1,
                    totalChannelCount: 3
                ),
                sampleRate: 48000
            )
        }

        func stop() -> CallRecordingResult? {
            isRecording = false
            if let stopResult { return stopResult }

            guard let startedID else { return nil }
            return CallRecordingResult(
                id: startedID,
                startedAt: Date(timeIntervalSince1970: 1_756_400_000),
                duration: duration,
                trackURLs: trackURLs
            )
        }

        func cancel() { isRecording = false }
    }

    // MARK: - Сборка

    private func makeScratch() -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kekoso-call-coordinator-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeQueue(in directory: URL) -> TranscriptionQueue {
        TranscriptionQueue(
            transcriber: TrackTranscriber(),
            transcriptStore: FileTranscriptStore(fileURL: directory.appendingPathComponent("transcripts.jsonl")),
            queueStore: TranscriptionQueueStore(fileURL: directory.appendingPathComponent("queue.json")),
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media"))
        )
    }

    private func makeCoordinator(
        in directory: URL,
        capture: StubCapture
    ) -> (coordinator: CallRecordingCoordinator, store: RecordingStore) {
        let store = RecordingStore(rootURL: directory.appendingPathComponent("Recordings", isDirectory: true))
        let coordinator = CallRecordingCoordinator(
            capture: capture,
            store: store,
            queue: makeQueue(in: directory)
        )
        return (coordinator, store)
    }

    // MARK: - Тесты

    @Test("Кнопка раздела запускает и останавливает запись без монитора хоткеев")
    func toggleWithoutHotkeyMonitor() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        let capture = StubCapture()
        let (coordinator, store) = makeCoordinator(in: directory, capture: capture)

        coordinator.toggle()
        #expect(coordinator.isRecording)
        let saved = try #require(store.readAll().first)
        #expect(saved.state == .recording)
        #expect(capture.startedID == saved.id)

        coordinator.toggle()
        #expect(!coordinator.isRecording)
        let stopped = try #require(store.readAll().first)
        #expect(stopped.id == saved.id)
        #expect(stopped.state != .recording)

        coordinator.toggle()
        #expect(coordinator.isRecording)
        #expect(capture.startedID != saved.id)
        coordinator.stop()
    }

    @Test("Аудио и описание записи лежат в одной папке — идентификатор у них общий")
    func audioAndDescriptorShareOneFolder() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        let capture = StubCapture()
        let (coordinator, store) = makeCoordinator(in: directory, capture: capture)

        coordinator.start()

        let saved = try #require(coordinator.recordings.first)
        let startedID = try #require(capture.startedID)

        // Ровно то, что было сломано: захват писал по одному идентификатору, а описание
        // сохранялось под другим.
        #expect(saved.id == startedID)
        #expect(try store.readAll().count == 1)

        for track in RecordingTrack.allCases {
            let expected = store.trackURL(for: saved.id, track: track)
            #expect(capture.trackURLs[track] == expected)
            #expect(FileManager.default.fileExists(atPath: expected.path))
        }
    }

    @Test("Удаление записи уносит и описание, и аудиофайлы")
    func deleteRemovesAudioToo() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        let capture = StubCapture()
        let (coordinator, store) = makeCoordinator(in: directory, capture: capture)
        coordinator.start()

        let saved = try #require(coordinator.recordings.first)
        let audioURL = store.trackURL(for: saved.id, track: .system)
        #expect(FileManager.default.fileExists(atPath: audioURL.path))

        coordinator.delete(id: saved.id)

        #expect(coordinator.recordings.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: audioURL.path))
    }

    @Test("Папка для Finder — та самая, в которой лежит аудио")
    func finderFolderIsTheOneWithAudio() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        let capture = StubCapture()
        let (coordinator, store) = makeCoordinator(in: directory, capture: capture)
        coordinator.start()

        let saved = try #require(coordinator.recordings.first)
        let folder = try #require(coordinator.folderURL(for: saved.id))

        #expect(folder == store.trackURL(for: saved.id, track: .system).deletingLastPathComponent())
        let contents = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(contents.contains("system.aac"))
    }

    @Test("Случайное нажатие не оставляет ни карточки, ни файлов")
    func accidentalTapLeavesNothing() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        let capture = StubCapture()
        capture.duration = 1
        let (coordinator, _) = makeCoordinator(in: directory, capture: capture)

        coordinator.start()
        coordinator.stop()

        #expect(coordinator.recordings.isEmpty)
        #expect(!coordinator.isRecording)
    }

    @Test("Захват, завершившийся сам, не оставляет переключатель в положении «идёт запись»")
    func selfFinishedCaptureDoesNotJamTheToggle() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        let capture = StubCapture()
        let (coordinator, _) = makeCoordinator(in: directory, capture: capture)

        coordinator.start()
        #expect(coordinator.isRecording)

        // Захват уже закрылся сам (железо ушло из-под записи) и отвечает `nil`.
        capture.stopResult = .some(nil)
        coordinator.stop()

        // Раньше здесь `isRecording` оставался поднятым навсегда, и запись больше нельзя было
        // ни начать, ни остановить до перезапуска приложения (REV-5).
        #expect(!coordinator.isRecording)
    }

    @Test("Повторный старт при идущей записи не создаёт второй записи")
    func startWhileRecordingIsIgnored() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        let capture = StubCapture()
        let (coordinator, _) = makeCoordinator(in: directory, capture: capture)

        coordinator.start()
        coordinator.start()

        #expect(coordinator.recordings.count == 1)
    }

    @Test("Первая запись показывает напоминание о согласии, вторая — уже нет")
    func consentReminderIsShownOnceAcrossRecordings() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        var shown = false
        let capture = StubCapture()
        let store = RecordingStore(rootURL: directory.appendingPathComponent("Recordings", isDirectory: true))
        let coordinator = CallRecordingCoordinator(
            capture: capture,
            store: store,
            queue: makeQueue(in: directory),
            hasShownConsentReminder: { shown },
            markConsentReminderShown: { shown = true }
        )

        coordinator.start()
        #expect(coordinator.notice == CallRecordingNotices.consentReminder)

        coordinator.notice = nil
        capture.duration = 1
        coordinator.stop()
        coordinator.start()

        #expect(coordinator.notice == nil)
    }

    // MARK: - Записи, прерванные перезапуском

    /// Поле 2026-09-01: пять карточек «Transcribing… 0%», ни одна из которых не двигалась и ни у
    /// одной не было кнопок — раздел показывает действия только у записи, с которой можно
    /// работать (`RecordingsViewLogic.isActionable`). Ждать их было бессмысленно: канал
    /// завершения дорожки жил в памяти процесса, которого больше нет.
    @Test("Распознавание, прерванное перезапуском, не остаётся вечным «Transcribing… 0%»")
    func interruptedTranscriptionBecomesActionable() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = RecordingStore(rootURL: directory.appendingPathComponent("Recordings", isDirectory: true))
        let stuck = CallRecording(
            id: UUID(),
            startedAt: Date(timeIntervalSince1970: 1_756_400_000),
            duration: 7260,
            state: .transcribing(0)
        )
        try store.save(stuck)

        // Новый процесс: координатор собирается заново поверх той же папки.
        let coordinator = CallRecordingCoordinator(
            capture: StubCapture(),
            store: store,
            queue: makeQueue(in: directory)
        )

        let recovered = try #require(coordinator.recordings.first)
        #expect(recovered.state.isInProgress == false, "иначе у записи по-прежнему нет ни одной кнопки")
        #expect(RecordingsViewLogic.isActionable(recovered), "«Transcribe Again» и удаление должны появиться")
        guard case .failed(let reason) = recovered.state else {
            Issue.record("ожидалось состояние .failed, получено \(recovered.state)")
            return
        }
        #expect(reason.contains("Transcribe again"), "человеку сказано, чем это чинится")
        // Состояние переживает и следующий запуск: оно записано на диск, а не поправлено в памяти.
        #expect(try store.readAll().first?.state.isInProgress == false)
    }

    @Test("Запись, прерванная на середине, тоже получает действия")
    func interruptedCaptureBecomesActionable() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = RecordingStore(rootURL: directory.appendingPathComponent("Recordings", isDirectory: true))
        try store.save(CallRecording(
            id: UUID(),
            startedAt: Date(timeIntervalSince1970: 1_756_400_000),
            duration: 0,
            state: .recording
        ))

        let coordinator = CallRecordingCoordinator(
            capture: StubCapture(),
            store: store,
            queue: makeQueue(in: directory)
        )

        let recovered = try #require(coordinator.recordings.first)
        #expect(RecordingsViewLogic.isActionable(recovered), "удалить её человек должен мочь")
    }

    @Test("Готовая запись перезапуском не трогается")
    func readyRecordingSurvivesRestartUntouched() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = RecordingStore(rootURL: directory.appendingPathComponent("Recordings", isDirectory: true))
        let lines = [CallTranscriptLine(track: .system, text: "hello", startTime: 0, endTime: 1)]
        try store.save(CallRecording(
            id: UUID(),
            startedAt: Date(timeIntervalSince1970: 1_756_400_000),
            duration: 60,
            state: .ready,
            lines: lines
        ))

        let coordinator = CallRecordingCoordinator(
            capture: StubCapture(),
            store: store,
            queue: makeQueue(in: directory)
        )

        let recording = try #require(coordinator.recordings.first)
        #expect(recording.state == .ready)
        #expect(recording.lines.count == 1, "восстановление не имеет права трогать готовую ленту")
    }
}

extension CallRecordingCoordinatorTests {
    /// Настоящее чтение с диска и передача сегментов обеих сторон без загрузки модели.
    private nonisolated struct TrackTranscriber: FileTranscribing {
        func transcribe(
            fileAt url: URL, language: ASRLanguage?, progress: @escaping (Double) -> Void
        ) async throws -> Transcript {
            guard let samples = AudioFileDecoder.decode(url), !samples.isEmpty else {
                throw FileTranscribingError.transcriptionFailed("Нет звука")
            }
            let isSystem = url.lastPathComponent.hasPrefix("system")
            let start = isSystem ? 0.1 : 1.0
            let text = isSystem ? "Привет" : "Здравствуйте"
            return Transcript(text: text, segments: [Segment(text: text, startTime: start, endTime: start + 0.4)])
        }
    }

    @Test("После сбоя обе дорожки проходят проверку и две повторные расшифровки без автозапуска")
    func interruptedAudioCanBeRetried() async throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RecordingStore(rootURL: directory.appendingPathComponent("Recordings"))
        let id = UUID()
        try store.save(CallRecording(id: id, startedAt: Date(), duration: 0, state: .recording))
        for track in RecordingTrack.allCases {
            let url = store.trackURL(for: id, track: track)
            let writer = try TrackWriter(url: url, sampleRate: 24000)
            writer.enqueue((0..<48000).map { sin(Float($0) * 0.1) * 0.3 })
            writer.close()
            if track == .microphone {
                var data = try Data(contentsOf: url)
                data.removeLast(2)
                try data.write(to: url)
            }
        }
        let queue = makeQueue(in: directory)
        let coordinator = CallRecordingCoordinator(capture: StubCapture(), store: store, queue: queue)
        try await waitForResult(coordinator)
        let recovered = try #require(coordinator.recordings.first)
        #expect(recovered.duration > 1.8)
        #expect(queue.jobs.isEmpty)
        #expect(RecordingsViewLogic.isActionable(recovered))
        for _ in 0..<2 {
            coordinator.retranscribe(id: id)
            try await waitForResult(coordinator)
            #expect(coordinator.recordings.first?.state == .ready)
            #expect(try store.readAll().first?.lines.map(\.track) == [.system, .microphone])
            #expect(queue.jobs.count == 2)
            #expect(queue.jobs.allSatisfy { $0.state == .done })
            let paths = queue.jobs.compactMap { $0.source.fileURL?.lastPathComponent }
            #expect(Set(paths) == ["microphone.recovered.aac", "system.aac"])
        }
    }

    private func waitForResult(_ coordinator: CallRecordingCoordinator) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while coordinator.recordings.first?.state.isInProgress == true, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.recordings.first?.state.isInProgress == false)
    }
}
