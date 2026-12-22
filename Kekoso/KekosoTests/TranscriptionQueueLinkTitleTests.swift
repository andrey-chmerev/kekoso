//
//  TranscriptionQueueLinkTitleTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Путь названия видео от загрузчика до диска.
///
/// `TranscriptionQueueTitleTests` рядом проверяет только хранилище — что `title`, положенный
/// в задачу руками, переживает запись и чтение. Здесь проверяется то, чего не проверял никто:
/// доходит ли название, отданное загрузчиком, до сохранённой очереди. Именно на этом участке
/// оно и терялось — строка подписывалась названием до перезапуска и снова ссылкой после.
@MainActor
@Suite("Название видео от загрузчика до диска")
struct TranscriptionQueueLinkTitleTests {
    /// Загрузчик, который ничего не качает: отдаёт готовую фикстуру и название.
    private final class StubYouTubeSource: YouTubeAudioSource, @unchecked Sendable {
        let fileURL: URL
        let title: String?

        /// Сколько раз спрашивали название отдельно от загрузки — этим отличается дозагрузка
        /// от обычного прохода задачи.
        private(set) var titleRequests: [URL] = []

        init(fileURL: URL, title: String?) {
            self.fileURL = fileURL
            self.title = title
        }

        func title(for url: URL) async -> String? {
            titleRequests.append(url)
            return title
        }

        func downloadAudio(
            from url: URL,
            jobID: UUID,
            progress: @escaping @Sendable (Double) -> Void
        ) async throws -> YouTubeAudioDownload {
            progress(1)
            return YouTubeAudioDownload(fileURL: fileURL, duration: 0.05, title: title)
        }
    }

    /// Распознаватель-заглушка: очередь должна дойти до `.done`, а что именно распозналось —
    /// не предмет этого сьюта.
    private final class StubTranscriber: FileTranscribing {
        func transcribe(
            fileAt url: URL,
            language: ASRLanguage?,
            progress: @escaping (Double) -> Void
        ) async throws -> Transcript {
            progress(1)
            return Transcript(text: "текст")
        }
    }

    @Test("название, отданное загрузчиком, лежит в сохранённой очереди после завершения задачи")
    func titleFromDownloaderReachesDisk() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)
        let queueFileURL = directory.appendingPathComponent("transcription-queue.json")
        let queueStore = TranscriptionQueueStore(fileURL: queueFileURL)
        let link = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ"))

        let queue = TranscriptionQueue(
            transcriber: StubTranscriber(),
            transcriptStore: FileTranscriptStore(
                fileURL: directory.appendingPathComponent("file-transcripts.jsonl")
            ),
            queueStore: queueStore,
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media")),
            youtubeAudioSource: StubYouTubeSource(fileURL: audioURL, title: "Разбор Liquid Glass")
        )

        _ = queue.enqueue(.link(link))
        await waitUntil("задача-ссылка дошла до терминального состояния") {
            queue.jobs.first.map { TranscriptionQueueLogic.isTerminal($0.state) } ?? false
        }

        // Сперва память: если название не доехало даже сюда, ломать надо не хранилище.
        #expect(queue.jobs.first?.title == "Разбор Liquid Glass")

        // Затем диск — то, что человек увидит после перезапуска.
        let reloaded = TranscriptionQueueStore(fileURL: queueFileURL).load()
        #expect(reloaded.first?.title == "Разбор Liquid Glass")
    }

    @Test("загрузчик без названия оставляет задачу без него — подписью останется ссылка")
    func missingTitleStaysMissing() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)
        let queueFileURL = directory.appendingPathComponent("transcription-queue.json")
        let link = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ"))

        let queue = TranscriptionQueue(
            transcriber: StubTranscriber(),
            transcriptStore: FileTranscriptStore(
                fileURL: directory.appendingPathComponent("file-transcripts.jsonl")
            ),
            queueStore: TranscriptionQueueStore(fileURL: queueFileURL),
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media")),
            youtubeAudioSource: StubYouTubeSource(fileURL: audioURL, title: nil)
        )

        _ = queue.enqueue(.link(link))
        await waitUntil("задача-ссылка дошла до терминального состояния") {
            queue.jobs.first.map { TranscriptionQueueLogic.isTerminal($0.state) } ?? false
        }

        #expect(TranscriptionQueueStore(fileURL: queueFileURL).load().first?.title == nil)
    }

    // MARK: - Дозагрузка названий (задача завершилась без него)

    @Test("задача-ссылка без названия получает его при открытии раздела и сохраняет на диск")
    func backfillFillsMissingTitle() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)
        let queueFileURL = directory.appendingPathComponent("transcription-queue.json")
        let link = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ"))

        // Ровно то, что лежит на диске у человека, обновившегося со старой версии: задача
        // завершена, названия нет и появиться ему больше неоткуда.
        TranscriptionQueueStore(fileURL: queueFileURL).save([
            TranscriptionJob(source: .link(link), state: .done)
        ])

        let source = StubYouTubeSource(fileURL: audioURL, title: "Разбор Liquid Glass")
        let queue = TranscriptionQueue(
            transcriber: StubTranscriber(),
            transcriptStore: FileTranscriptStore(
                fileURL: directory.appendingPathComponent("file-transcripts.jsonl")
            ),
            queueStore: TranscriptionQueueStore(fileURL: queueFileURL),
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media")),
            youtubeAudioSource: source
        )

        await queue.backfillMissingTitles()

        #expect(queue.jobs.first?.title == "Разбор Liquid Glass")
        #expect(TranscriptionQueueStore(fileURL: queueFileURL).load().first?.title == "Разбор Liquid Glass")
    }

    @Test("у задачи с названием дозагрузка не спрашивает ничего — лишних обращений к сети нет")
    func backfillSkipsJobsThatAlreadyHaveTitle() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)
        let queueFileURL = directory.appendingPathComponent("transcription-queue.json")
        let link = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ"))
        let fileURL = directory.appendingPathComponent("clip.mp4")

        TranscriptionQueueStore(fileURL: queueFileURL).save([
            TranscriptionJob(source: .link(link), state: .done, title: "Уже есть"),
            // Файл названия не имеет по определению — его имя и так видно в пути.
            TranscriptionJob(source: .file(fileURL), state: .done)
        ])

        let source = StubYouTubeSource(fileURL: audioURL, title: "Другое название")
        let queue = TranscriptionQueue(
            transcriber: StubTranscriber(),
            transcriptStore: FileTranscriptStore(
                fileURL: directory.appendingPathComponent("file-transcripts.jsonl")
            ),
            queueStore: TranscriptionQueueStore(fileURL: queueFileURL),
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media")),
            youtubeAudioSource: source
        )

        await queue.backfillMissingTitles()

        #expect(source.titleRequests.isEmpty)
        #expect(queue.jobs.first?.title == "Уже есть")
    }

    @Test("YouTube не отдал название — задача остаётся без него, подписью будет ссылка")
    func backfillSurvivesMissingTitle() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)
        let queueFileURL = directory.appendingPathComponent("transcription-queue.json")
        let link = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ"))

        TranscriptionQueueStore(fileURL: queueFileURL).save([
            TranscriptionJob(source: .link(link), state: .done)
        ])

        let queue = TranscriptionQueue(
            transcriber: StubTranscriber(),
            transcriptStore: FileTranscriptStore(
                fileURL: directory.appendingPathComponent("file-transcripts.jsonl")
            ),
            queueStore: TranscriptionQueueStore(fileURL: queueFileURL),
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media")),
            youtubeAudioSource: StubYouTubeSource(fileURL: audioURL, title: nil)
        )

        await queue.backfillMissingTitles()

        #expect(queue.jobs.first?.title == nil)
        #expect(TranscribeViewLogic.displayName(for: try #require(queue.jobs.first)) == link.absoluteString)
    }
}
