//
//  TranscriptionQueueVocabularyTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Словарь пользователя применяется не только к диктовке, но и к распознаванию файлов и ссылок.
///
/// До 2026-08-28 не применялся: `CompositeTextPostProcessor` был подключён единственным местом
/// — `DictationCoordinator`, — а очередь файлов отдавала сырой вывод движка. Заметно это было
/// только живьём и выглядело как «правило добавилось и не работает»: правило сохранялось в
/// `vocabulary.json` корректно, приложение о нём знало, а замены не происходило — молча,
/// вопреки описанию `vocabulary_list`, которое обещает агенту применение правил «to transcribed
/// text after recognition». Ни один тест этого не видел, потому что проверяли обе половины
/// порознь: словарь — на постобработчике, очередь — на движке.
@Suite("Очередь распознавания — словарь пользователя")
struct TranscriptionQueueVocabularyTests {

    /// Подставная постобработка: одна замена, зафиксированная в тесте, — проверяется не
    /// качество словаря (это дело `VocabularyPostProcessorTests`), а сам факт, что очередь
    /// вообще прогоняет через неё результат.
    private struct ReplacingPostProcessor: TextPostProcessing {
        let from: String
        let to: String

        func process(_ text: String) -> String {
            text.replacingOccurrences(of: from, with: to)
        }
    }

    private func makeQueue(directory: URL, transcript: Transcript) -> TranscriptionQueue {
        TranscriptionQueue(
            transcriber: FixedTranscriptTranscriber(transcript: transcript),
            transcriptStore: FileTranscriptStore(
                fileURL: directory.appendingPathComponent("file-transcripts.jsonl")
            ),
            queueStore: TranscriptionQueueStore(
                fileURL: directory.appendingPathComponent("transcription-queue.json")
            ),
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media")),
            postProcessor: ReplacingPostProcessor(from: "ресепшн", to: "reception")
        )
    }

    @Test("правило словаря применяется к тексту распознанного файла, а не только к диктовке")
    func vocabularyAppliesToFileTranscription() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)

        let queue = makeQueue(
            directory: directory,
            transcript: Transcript(text: "Справа у нас также ресепшн, слева.")
        )
        let job = try #require(queue.enqueue(.file(audioURL)))
        // Ждём именно результат, а не состояние `.done`: очередь помечает задачу выполненной
        // на строку раньше, чем кладёт результат в `completionResults`, и ожидание состояния
        // выпускало бы тест вперёд самого результата.
        await waitUntil(timeout: 15) { queue.completionResults[job.id] != nil }

        let result = try #require(queue.completionResults[job.id])
        guard case .finished(let transcript) = result else {
            Issue.record("задача обязана завершиться успешно, получено \(result)")
            return
        }
        #expect(transcript.text == "Справа у нас также reception, слева.")
    }

    @Test("правило совпадает со словом, склеенным из подсловных кусков, а не с каждым куском")
    func vocabularyAppliesToSubwordTokens() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)

        // Ровно та дробность, что отдаёт Parakeet на реальном файле, — куски слова, а не слова.
        let queue = makeQueue(
            directory: directory,
            transcript: Transcript(
                text: "Справа ресепшн.",
                segments: [
                    Segment(text: "Справа", startTime: 0, endTime: 0.4),
                    Segment(text: " ре", startTime: 0.4, endTime: 0.5),
                    Segment(text: "се", startTime: 0.5, endTime: 0.6),
                    Segment(text: "п", startTime: 0.6, endTime: 0.7),
                    Segment(text: "ш", startTime: 0.7, endTime: 0.8),
                    Segment(text: "н.", startTime: 0.8, endTime: 0.9)
                ]
            )
        )
        let job = try #require(queue.enqueue(.file(audioURL)))
        await waitUntil(timeout: 15) { queue.completionResults[job.id] != nil }

        let result = try #require(queue.completionResults[job.id])
        guard case .finished(let transcript) = result else {
            Issue.record("задача обязана завершиться успешно, получено \(result)")
            return
        }

        // Слова, собранного из сегментов, достаточно: именно так их читают субтитры.
        let words = WordTimingLogic.words(from: transcript.segments)
        #expect(words.map(\.text) == ["Справа", "reception."])
        // Тайминги исправленного слова накрывают весь диапазон его кусков.
        #expect(words.last?.startTime == 0.4)
        #expect(words.last?.endTime == 0.9)
        // Нетронутое слово осталось своим токеном как было.
        #expect(transcript.segments.first?.text == "Справа")
    }

    @Test("без постобработки очередь отдаёт текст движка как есть — мягкое отсутствие")
    func withoutPostProcessorTextIsUntouched() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)

        let queue = TranscriptionQueue(
            transcriber: FixedTranscriptTranscriber(transcript: Transcript(text: "ресепшн")),
            transcriptStore: FileTranscriptStore(
                fileURL: directory.appendingPathComponent("file-transcripts.jsonl")
            ),
            queueStore: TranscriptionQueueStore(
                fileURL: directory.appendingPathComponent("transcription-queue.json")
            ),
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media"))
        )
        let job = try #require(queue.enqueue(.file(audioURL)))
        // Ждём именно результат, а не состояние `.done`: очередь помечает задачу выполненной
        // на строку раньше, чем кладёт результат в `completionResults`, и ожидание состояния
        // выпускало бы тест вперёд самого результата.
        await waitUntil(timeout: 15) { queue.completionResults[job.id] != nil }

        let result = try #require(queue.completionResults[job.id])
        guard case .finished(let transcript) = result else {
            Issue.record("задача обязана завершиться успешно, получено \(result)")
            return
        }
        #expect(transcript.text == "ресепшн")
    }
}

/// Движок, отдающий заранее заданный результат: проверяется путь текста после распознавания,
/// а не само распознавание.
private struct FixedTranscriptTranscriber: FileTranscribing {
    let transcript: Transcript

    func transcribe(
        fileAt fileURL: URL,
        language: ASRLanguage?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Transcript {
        progress(1)
        return transcript
    }
}
