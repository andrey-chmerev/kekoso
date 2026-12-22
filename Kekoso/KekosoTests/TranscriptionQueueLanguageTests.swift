//
//  TranscriptionQueueLanguageTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Язык, назначенный модели, действует на всё распознавание, а не только на диктовку.
///
/// До 2026-09-01 не действовал: `AppEnvironment.activeModelLanguage()` читал ровно один
/// потребитель — `DictationCoordinator.languageHint`, — а файл, ссылка и запись созвона уходили
/// в очередь без языка, то есть в auto. Настройка в Models library при этом обещает обратное
/// («Recognition languages are chosen per model»), и человек, назначивший модели русский,
/// получал определение языка заново на каждом куске: на коротких и шумных фрагментах движок
/// ошибается языком целиком.
@MainActor
@Suite("Очередь распознавания — язык модели")
struct TranscriptionQueueLanguageTests {
    private func makeQueue(directory: URL) -> TranscriptionQueue {
        TranscriptionQueue(
            transcriber: StubTranscriber(text: "hello"),
            transcriptStore: FileTranscriptStore(
                fileURL: directory.appendingPathComponent("file-transcripts.jsonl")
            ),
            queueStore: TranscriptionQueueStore(
                fileURL: directory.appendingPathComponent("transcription-queue.json")
            ),
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media"))
        )
    }

    @Test("файл, поставленный без языка, получает язык активной модели")
    func fileInheritsModelLanguage() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let queue = makeQueue(directory: directory)
        queue.defaultLanguage = { .russian }

        let job = try #require(queue.enqueue(.file(directory.appendingPathComponent("call.m4a"))))

        #expect(job.language == .russian)
    }

    @Test("запись созвона наследует тот же язык, что и диктовка")
    func recordingInheritsModelLanguage() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let queue = makeQueue(directory: directory)
        queue.defaultLanguage = { .russian }

        let job = try #require(queue.enqueue(
            .recording(id: UUID(), track: .system, url: directory.appendingPathComponent("system.m4a"))
        ))

        #expect(job.language == .russian)
    }

    @Test("явно выбранный язык сильнее языка модели")
    func explicitLanguageWins() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let queue = makeQueue(directory: directory)
        queue.defaultLanguage = { .russian }

        // Пикер в разделе Transcribe и параметр `transcribe_file`/`transcribe_url` — это выбор
        // человека для конкретного файла, и подставленное умолчание не имеет права его перебить.
        let job = try #require(queue.enqueue(
            .file(directory.appendingPathComponent("interview.m4a")),
            language: .english
        ))

        #expect(job.language == .english)
    }

    @Test("без назначенного языка задача остаётся в auto")
    func autoStaysAutoWhenModelHasNoLanguage() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // `Auto` в Models library — законный выбор, а не отсутствие настройки: человек мог
        // намеренно оставить определение языка движку, и подставлять ему что-то своё нельзя.
        let queue = makeQueue(directory: directory)

        let job = try #require(queue.enqueue(.file(directory.appendingPathComponent("mixed.m4a"))))

        #expect(job.language == nil)
    }

    @Test("язык берётся на момент постановки, а не запоминается при запуске")
    func languageIsReadAtEnqueueTime() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // Модель и её язык человек меняет, пока приложение работает: снимок, взятый один раз
        // при сборке очереди, устарел бы к первому же файлу после смены.
        var current: ASRLanguage? = .russian
        let queue = makeQueue(directory: directory)
        queue.defaultLanguage = { current }

        let first = try #require(queue.enqueue(.file(directory.appendingPathComponent("one.m4a"))))
        current = .english
        let second = try #require(queue.enqueue(.file(directory.appendingPathComponent("two.m4a"))))

        #expect(first.language == .russian)
        #expect(second.language == .english)
    }
}
