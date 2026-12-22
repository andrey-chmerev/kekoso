//
//  YouTubeAudioSourceTests.swift
//  KekosoTests
//

import AVFoundation
import Foundation
import Testing
@testable import Kekoso

/// Тесты `YouTubeKitAudioSource` (R18–R20, AC18, AC23) — без реальной сети: разбор ссылки и
/// картирование ошибок YouTubeKit не ходят в сеть по конструкции (первое — своя копия regexp,
/// второе требовало бы `import YouTubeKit`, которого у `KekosoTests` нет намеренно), а
/// скачивание и проверка результата протестированы на `file://`-фикстурах —
/// `URLSession.download(from:)` одинаково работает и для `https://`, и для локального файла.
///
/// Единственное, что этот файл не проверяет, — сам вызов `YouTube(videoID:methods:[.local]).streams`
/// (`resolveAudioStreamURL`): он требует настоящего видео на настоящих серверах YouTube, поэтому
/// не тестируется автотестами (см. отчёт задачи).
@Suite("Загрузка аудио по ссылке YouTube (YouTubeKitAudioSource)")
struct YouTubeAudioSourceTests {
    private enum FixtureError: Error {
        case missingTrack
    }

    // MARK: - Разбор ссылки (R18, AC18) — без сети

    @Test(
        "videoID(from:) достаёт ID из типичных форм ссылки",
        arguments: [
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLxyz&index=3", "dQw4w9WgXcQ"),
            ("https://m.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://music.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://youtu.be/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://youtu.be/dQw4w9WgXcQ?t=30", "dQw4w9WgXcQ"),
            ("https://www.youtube.com/shorts/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://www.youtube.com/embed/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://www.youtube.com/live/dQw4w9WgXcQ", "dQw4w9WgXcQ")
        ]
    )
    func extractsVideoIDFromKnownLinkForms(input: String, expectedID: String) throws {
        guard let url = URL(string: input) else {
            Issue.record("невалидный URL в фикстуре теста: \(input)")
            return
        }
        #expect(try YouTubeKitAudioSource.videoID(from: url) == expectedID)
    }

    @Test(
        "videoID(from:) отказывает на ссылках, которые не про YouTube-видео",
        arguments: [
            "https://example.com/watch?v=dQw4w9WgXcQ",
            "https://vimeo.com/123456789",
            "https://www.youtube.com/",
            "https://www.youtube.com/channel/UCabcdefghijklmno",
            "https://youtu.be/",
            "https://www.youtube.com/watch?v=short"
        ]
    )
    func rejectsNonVideoLinks(input: String) throws {
        guard let url = URL(string: input) else {
            Issue.record("невалидный URL в фикстуре теста: \(input)")
            return
        }
        #expect(throws: YouTubeAudioSourceError.invalidLink) {
            try YouTubeKitAudioSource.videoID(from: url)
        }
    }

    // MARK: - Скачивание и проверка (R31, Pitfall 1) — на `file://`, без сети YouTube

    @Test("скачанный файл кладётся в каталог задачи, длительность считается по AVAudioFile")
    func downloadsAndProbesRealAudio() async throws {
        let scratch = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Расширение задаёт контейнер, который пишет `AVAudioFile`, а скачанный файл называется
        // `audio.m4a` — фикстура обязана быть настоящим m4a, иначе AVFoundation разбирает не тот
        // формат и путь честно отвечает `.damagedDownload`. itag 140 — это как раз AAC в m4a.
        let sourceURL = scratch.appendingPathComponent("stream-source.m4a")
        try writeAudioFixture(at: sourceURL, duration: 1.0)

        let mediaStorage = TemporaryMediaStorage(baseDirectory: scratch.appendingPathComponent("tmp-media"))
        let source = YouTubeKitAudioSource(temporaryStorage: mediaStorage)
        let jobID = UUID()

        let result = try await source.downloadAndProbe(
            streamURL: sourceURL,
            destinationFileName: "audio.m4a",
            jobID: jobID
        )

        let expectedDirectory = try mediaStorage.directory(for: jobID)
        #expect(result.fileURL == expectedDirectory.appendingPathComponent("audio.m4a"))
        #expect(FileManager.default.fileExists(atPath: result.fileURL.path))
        // Не 0 и не мусорное значение — «врёт вдвое» из Pitfall 1 относится к `AVURLAsset`,
        // которым этот путь не пользуется вовсе (см. `MediaProbe.probe`).
        #expect(result.duration > 0.9 && result.duration < 1.1)
    }

    @Test("повреждённая загрузка даёт .damagedDownload, а не молча проходит как аудио")
    func damagedDownloadIsReported() async throws {
        let scratch = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let sourceURL = scratch.appendingPathComponent("garbage-source.bin")
        try Data("это не аудиофайл, а мусор".utf8).write(to: sourceURL)

        let mediaStorage = TemporaryMediaStorage(baseDirectory: scratch.appendingPathComponent("tmp-media"))
        let source = YouTubeKitAudioSource(temporaryStorage: mediaStorage)

        await #expect(throws: YouTubeAudioSourceError.damagedDownload) {
            try await source.downloadAndProbe(
                streamURL: sourceURL,
                destinationFileName: "audio.m4a",
                jobID: UUID()
            )
        }
    }

    @Test("недоступный источник даёт .network, а не проваливается непонятной ошибкой")
    func missingSourceIsReportedAsNetworkError() async throws {
        let scratch = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let missingURL = scratch.appendingPathComponent("does-not-exist.bin")
        let mediaStorage = TemporaryMediaStorage(baseDirectory: scratch.appendingPathComponent("tmp-media"))
        let source = YouTubeKitAudioSource(temporaryStorage: mediaStorage)

        do {
            _ = try await source.downloadAndProbe(
                streamURL: missingURL,
                destinationFileName: "audio.m4a",
                jobID: UUID()
            )
            Issue.record("ожидалась ошибка .network для несуществующего источника")
        } catch let error as YouTubeAudioSourceError {
            guard case .network = error else {
                Issue.record("ожидался .network, получено \(error)")
                return
            }
        } catch {
            Issue.record("ожидалась типизированная YouTubeAudioSourceError, получено \(error)")
        }
    }

    // MARK: - Протокол действительно подменяем (готовность к Task 28)

    @Test("YouTubeAudioSource — узкий протокол, подменяемый подставной реализацией")
    func protocolIsSubstitutableWithAFake() async throws {
        let fake = FakeYouTubeAudioSource(result: .success(YouTubeAudioDownload(
            fileURL: URL(fileURLWithPath: "/tmp/fake/audio.m4a"),
            duration: 42
        )))
        let source: YouTubeAudioSource = fake

        guard let url = URL(string: "https://youtu.be/dQw4w9WgXcQ") else {
            Issue.record("невалидный URL в фикстуре теста")
            return
        }
        let download = try await source.downloadAudio(from: url, jobID: UUID()) { _ in }
        #expect(download.duration == 42)
    }

    // MARK: - Окружение теста

    private func makeScratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("YouTubeAudioSourceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Короткий валидный несжатый аудиофайл — тот же приём, что в `TemporaryMediaStorageTests`:
    /// `MediaProbe` реальная, а не подставная, поэтому нужен файл, который она реально откроет.
    /// Расширение файла не имеет значения для чтения — `AVAudioFile` определяет формат по
    /// содержимому, не по имени (проверено на этой машине 21.08.2026), поэтому этим же файлом
    /// можно притвориться содержимым, скачанным под именем `audio.m4a`.
    private func writeAudioFixture(at url: URL, duration: TimeInterval) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) else {
            throw FixtureError.missingTrack
        }
        // AAC в m4a, а не несжатый PCM: скачанная с YouTube дорожка (itag 140) именно такая,
        // и путь загрузки проверяет её тем же `MediaProbe`, что и обычные файлы.
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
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
}

/// Подставная реализация для `protocolIsSubstitutableWithAFake` — без обращения к диску и сети.
private struct FakeYouTubeAudioSource: YouTubeAudioSource {
    let result: Result<YouTubeAudioDownload, Error>

    func downloadAudio(
        from url: URL,
        jobID: UUID,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> YouTubeAudioDownload {
        try result.get()
    }

    func title(for url: URL) async -> String? {
        (try? result.get())?.title
    }
}

// MARK: - Страж: режим .remote нигде не появляется в исходниках (R20, Pitfall 20)

/// Проверяет по исходникам весь таргет `Kekoso`, а не глазами на код-ревью: `.remote` —
/// режим извлечения YouTubeKit, который отправляет трафик на сторонний Cloudflare Worker
/// автора пакета (README пакета, раздел "Remote Fallback") — прямое нарушение обещания
/// локальности. R20 требует, чтобы этот режим не встречался в коде вообще и не выводился в
/// настройки; тест это гарантирует детерминированно, а не полагается на внимательность ревьюера.
@Suite("Страж: YouTubeKit .remote нигде не используется (R20)")
struct YouTubeRemoteModeGuardTests {
    @Test(".remote не встречается ни в одном .swift файле таргета Kekoso")
    func remoteModeNeverAppearsInAppSources() throws {
        let sources = try swiftSourceFiles(in: appSourcesDirectory())
        #expect(!sources.isEmpty, "не нашлось ни одного .swift файла — путь к исходникам, вероятно, неверный")

        let pattern = try NSRegularExpression(pattern: "\\.remote\\b")
        var offenders: [String] = []
        for fileURL in sources {
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            let range = NSRange(contents.startIndex..<contents.endIndex, in: contents)
            if pattern.firstMatch(in: contents, options: [], range: range) != nil {
                offenders.append(fileURL.lastPathComponent)
            }
        }
        #expect(offenders.isEmpty, "найден `.remote` в: \(offenders.joined(separator: ", "))")
    }

    /// Каталог исходников таргета `Kekoso` — считается от `#filePath` этого тестового файла,
    /// тот же приём, что `assetsCatalogURL()` в `KekosoThemeTests` (источник истины — файлы
    /// на диске, а не то, что успел скомпилировать Xcode в бандл теста).
    private func appSourcesDirectory() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Kekoso")
    }

    private func swiftSourceFiles(in directory: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var files: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            files.append(url)
        }
        return files
    }
}
