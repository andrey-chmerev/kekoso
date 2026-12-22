//
//  MCPTranscriptionToolsTestSupport.swift
//  KekosoTests
//

import Foundation
import KekosoMCPKit
@testable import Kekoso

// Стенд `MCPTranscriptionToolsTests`/`MCPTranscriptionToolsFailureTests`: фейковые
// `FileTranscribing`/`YouTubeAudioSource` и сборщики событий. Вынесен отдельным файлом по
// образцу `TranscriptionQueueTestSupport.swift` — оба сьюта остаются списком проверок, а не
// наполовину стендом (`type_body_length`/`file_length` иначе упирались бы в потолок swiftlint).
// Типы не `private`: видны из обоих файлов сьютов, их потребителей.

/// Держит распознавание на паузе, пока тест не вызовет `open()` — тот же приём, что
/// `CompletionGate` в `TranscriptionQueueCompletionTests`, отдельным типом ради изоляции файлов.
actor ToolsGate {
    private(set) var opened = false
    func open() { opened = true }
}

/// Собирает пути, отданные тестовому `fileOpener`, — обычный класс, а не `actor`: весь путь
/// вызова синхронен на `MainActor` (см. doc-комментарий `MCPTranscriptionTools`), гонки нет.
final class OpenedPathsRecorder: @unchecked Sendable {
    private(set) var paths: [String] = []
    func record(_ path: String) { paths.append(path) }
}

/// Собирает кадры прогресса, отданные инструменту, — тем же приёмом и по той же причине, что
/// и `OpenedPathsRecorder`.
final class ProgressCollector: @unchecked Sendable {
    private(set) var events: [MCPWireProgress] = []
    func record(_ event: MCPWireProgress) { events.append(event) }
}

/// Минимальный `FileTranscribing`: завершается сразу с заданным текстом, эмитит один кадр
/// прогресса — этого достаточно для сценариев, где сам текст прогресса не предмет проверки.
final class StubTranscriber: FileTranscribing, @unchecked Sendable {
    let text: String
    init(text: String) { self.text = text }

    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript {
        progress(1)
        return Transcript(text: text)
    }
}

/// Эмитит заданную последовательность долей выполнения с паузой между кадрами — нужен, чтобы
/// показать, что прогресс идёт несколькими кадрами, а не одним значением в конце (R7).
final class TickingTranscriber: FileTranscribing, @unchecked Sendable {
    let ticks: [Double]
    let text: String

    init(ticks: [Double], text: String) {
        self.ticks = ticks
        self.text = text
    }

    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript {
        for tick in ticks {
            progress(tick)
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        return Transcript(text: text)
    }
}

/// Держит распознавание на паузе, пока тест не вызовет `gate.open()` — тем же приёмом, что
/// `GatedTranscriber` в `TranscriptionQueueCompletionTests`, отдельным типом ради изоляции
/// файлов сьютов друг от друга.
final class GatedStubTranscriber: FileTranscribing, @unchecked Sendable {
    let gate: ToolsGate
    init(gate: ToolsGate) { self.gate = gate }

    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript {
        while await !gate.opened {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 4_000_000)
        }
        try Task.checkCancellation()
        return Transcript(text: "текст после паузы")
    }
}

/// Модель «не установлена» — тот же текст, что реально бросает `FluidAudioFileTranscriber`
/// (`verifyModelIsInstalled`), чтобы тест проверял настоящую формулировку, а не выдуманную.
final class ModelNotInstalledTranscriber: FileTranscribing, @unchecked Sendable {
    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript {
        throw FileTranscribingError.prepareFailed(
            "speech model is not installed at /fake/path — install it in Models library"
        )
    }
}

/// Загрузчик-заглушка: отдаёт готовую фикстуру без реального скачивания — тем же приёмом, что
/// `StubYouTubeSource` в `TranscriptionQueueLinkTitleTests`.
final class SuccessYouTubeSource: YouTubeAudioSource, @unchecked Sendable {
    let fileURL: URL
    init(fileURL: URL) { self.fileURL = fileURL }

    func title(for url: URL) async -> String? { nil }

    func downloadAudio(
        from url: URL,
        jobID: UUID,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> YouTubeAudioDownload {
        progress(1)
        return YouTubeAudioDownload(fileURL: fileURL, duration: 0.05, title: nil)
    }
}

/// Загрузчик, которого SSRF-отказ обязан остановить раньше, чем он вообще вызовется —
/// `downloadCallCount` доказывает, что до сети дело не дошло.
final class NeverCalledYouTubeSource: YouTubeAudioSource, @unchecked Sendable {
    private(set) var downloadCallCount = 0

    func title(for url: URL) async -> String? { nil }

    func downloadAudio(
        from url: URL,
        jobID: UUID,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> YouTubeAudioDownload {
        downloadCallCount += 1
        throw YouTubeAudioSourceError.invalidLink
    }
}

/// Загрузчик, всегда падающий заданным типизированным отказом — для прохода по всем одиннадцати
/// случаям `YouTubeAudioSourceError`.
final class FailingYouTubeSource: YouTubeAudioSource, @unchecked Sendable {
    let error: YouTubeAudioSourceError
    init(error: YouTubeAudioSourceError) { self.error = error }

    func title(for url: URL) async -> String? { nil }

    func downloadAudio(
        from url: URL,
        jobID: UUID,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> YouTubeAudioDownload {
        throw error
    }
}
