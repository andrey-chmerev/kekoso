//
//  FileTranscribingTests.swift
//  KekosoTests
//

import Foundation
import Testing

@testable import Kekoso

/// `FluidAudioFileTranscriber` грузит реальную модель Parakeet TDT v3
/// (~483 МБ, см. `ASREngineTests`) — весов на машине сборки CI нет, поэтому
/// здесь, как и в `ASREngineTests`, нет теста, вызывающего успешное
/// распознавание. Проверяется: типизированная (не крэш) ошибка при
/// отсутствующей модели, текстовые описания ошибок, и контракт протокола
/// `FileTranscribing` (сегменты, прогресс, отмена) через собственную
/// фейковую реализацию — `KekosoTests` не линкует `FluidAudio`
/// (см. `project.pbxproj`: у таргета `KekosoTests` пустой
/// `packageProductDependencies` и Frameworks без FluidAudio), поэтому фейк
/// не ссылается ни на один тип пакета.
///
/// Сквозное распознавание, точность таймингов на швах чанков (Pitfalls 9) и
/// отсутствие VAD на живой модели (Pitfalls 8) — отдельно, на живой модели,
/// Task 9.
@Suite("Файловая транскрибация (FileTranscribing)")
struct FileTranscribingTests {

    // MARK: - FluidAudioFileTranscriber: без весов модели

    @Test(
        "transcribe с пустым каталогом модели бросает типизированную FileTranscribingError.prepareFailed, а не падает"
    )
    func transcribeWithMissingModelThrowsTypedError() async {
        let emptyModelsDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("FileTranscribingTests-\(UUID().uuidString)", isDirectory: true)
        let transcriber = FluidAudioFileTranscriber(modelsDirectory: emptyModelsDirectory)

        do {
            _ = try await transcriber.transcribe(
                fileAt: URL(fileURLWithPath: "/nonexistent/audio.wav"),
                language: nil,
                progress: { _ in }
            )
            Issue.record("Ожидалась ошибка FileTranscribingError.prepareFailed")
        } catch let error as FileTranscribingError {
            guard case .prepareFailed = error else {
                Issue.record("Ожидался .prepareFailed, получено \(error)")
                return
            }
        } catch {
            Issue.record("Ожидалась типизированная FileTranscribingError, получено \(error)")
        }
    }

    @Test("FileTranscribingError имеет непустое текстовое описание для каждого случая")
    func errorsHaveLocalizedDescriptions() {
        let prepareFailed = FileTranscribingError.prepareFailed("boom")
        let transcriptionFailed = FileTranscribingError.transcriptionFailed("boom")

        #expect(prepareFailed.errorDescription?.isEmpty == false)
        #expect(transcriptionFailed.errorDescription?.isEmpty == false)
    }

    // MARK: - Контракт протокола FileTranscribing через фейковую реализацию

    @Test(
        "фейк FileTranscribing возвращает Transcript с непустыми сегментами, у каждого startTime < endTime"
    )
    func fakeTranscriberProducesValidSegments() async throws {
        let transcriber = FakeFileTranscriber(chunkCount: 3)
        var progressValues: [Double] = []

        let transcript = try await transcriber.transcribe(
            fileAt: URL(fileURLWithPath: "/tmp/fake.wav"),
            language: nil,
            progress: { progressValues.append($0) }
        )

        #expect(!transcript.segments.isEmpty)
        #expect(transcript.segments.allSatisfy { $0.startTime < $0.endTime })
        #expect(progressValues == [1.0 / 3, 2.0 / 3, 1.0])
    }

    @Test("отмена вызывающего Task прекращает распознавание фейковой реализации до завершения")
    func cancellingTaskStopsFakeTranscription() async {
        let transcriber = FakeFileTranscriber(chunkCount: 50)

        let task = Task {
            try await transcriber.transcribe(
                fileAt: URL(fileURLWithPath: "/tmp/fake.wav"),
                language: nil,
                progress: { _ in }
            )
        }
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }
}

// MARK: - Фейковая реализация FileTranscribing

/// Симулирует длительное распознавание чанками с проверкой отмены между
/// ними — подтверждает Done-критерий Task 2 «отмена через Task.cancel()
/// прекращает распознавание» без реальной модели, которую `KekosoTests` не
/// может линковать.
private nonisolated struct FakeFileTranscriber: FileTranscribing {
    let chunkCount: Int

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
            try await Task.sleep(nanoseconds: 20_000_000) // 20 мс — даёт отмене шанс сработать между чанками
        }
        return Transcript(text: segments.map(\.text).joined(separator: " "), segments: segments)
    }
}
