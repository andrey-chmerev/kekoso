//
//  MCPTranscriptionToolsTests.swift
//  KekosoTests
//

import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

/// `MCPTranscriptionTools` — обработчик `transcribe_file`/`transcribe_url` поверх той же
/// `TranscriptionQueue`, что ведёт раздел Transcribe (Task 24, R7, R8, R9).
///
/// Стенд переиспользует `makeScratchDirectory`/`writeAudioFixture`/`waitUntil` из
/// `TranscriptionQueueTestSupport.swift` (общий для всех сьютов очереди), а не заводит свою
/// копию: `MediaProbe` внутри очереди настоящая и ей нужен реальный, пусть и короткий, файл.
@MainActor
@Suite("MCPTranscriptionTools — transcribe_file и transcribe_url поверх очереди Transcribe")
struct MCPTranscriptionToolsTests {
    private let clientInfo = MCPClientInfo(name: "test-agent", version: "1.0")

    // MARK: - Фабрики стенда

    /// Отдельный `UserDefaults(suiteName:)` на каждый тест — настройки процесса разработчика
    /// в сьюте не участвуют.
    private func makePreferences() -> AppPreferences {
        let suiteName = "MCPTranscriptionToolsTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("не удалось создать UserDefaults(suiteName:) для теста")
            return AppPreferences()
        }
        return AppPreferences(defaults: defaults)
    }

    private func makeQueue(
        directory: URL,
        transcriber: FileTranscribing,
        youtubeAudioSource: YouTubeAudioSource? = nil,
        appState: AppState? = nil
    ) -> TranscriptionQueue {
        TranscriptionQueue(
            transcriber: transcriber,
            transcriptStore: FileTranscriptStore(fileURL: directory.appendingPathComponent("transcripts.jsonl")),
            queueStore: TranscriptionQueueStore(fileURL: directory.appendingPathComponent("queue.json")),
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media")),
            youtubeAudioSource: youtubeAudioSource,
            appState: appState
        )
    }

    private func makeRequest(
        tool: String,
        arguments: [String: MCPValue],
        requestID: String = "req-1"
    ) -> MCPWireRequest {
        MCPWireRequest(clientInfo: clientInfo, tool: tool, arguments: .object(arguments), requestID: requestID)
    }

    // MARK: - Тот же путь, что и UI

    @Test("transcribe_file распознаёт через ту же очередь и типы, что видит раздел Transcribe")
    func transcribeFileUsesSameQueueAndTypes() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)

        let queue = makeQueue(directory: directory, transcriber: StubTranscriber(text: "готовый текст"))
        let tools = MCPTranscriptionTools(
            queue: queue,
            preferences: makePreferences()
        )

        let outcome = await tools.run(
            makeRequest(tool: "transcribe_file", arguments: ["path": .string(audioURL.path)]),
            progress: { _ in }
        )

        guard case .text(let text, _) = outcome else {
            Issue.record("ожидался успешный текстовый исход, получено \(outcome)")
            return
        }
        #expect(text == "готовый текст")
        #expect(queue.jobs.count == 1, "второго пути распознавания появиться не должно")
        guard case .file(let enqueuedURL) = queue.jobs.first?.source else {
            Issue.record("ожидалась задача с файловым источником")
            return
        }
        #expect(enqueuedURL.lastPathComponent == "audio.caf")
    }

    @Test("transcribe_url скачивает аудио и распознаёт через ту же очередь, что видит UI")
    func transcribeURLUsesSameQueue() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloadedURL = directory.appendingPathComponent("downloaded.caf")
        try writeAudioFixture(at: downloadedURL)

        let youtubeSource = SuccessYouTubeSource(fileURL: downloadedURL)
        let queue = makeQueue(
            directory: directory,
            transcriber: StubTranscriber(text: "распознанный текст"),
            youtubeAudioSource: youtubeSource
        )
        let tools = MCPTranscriptionTools(
            queue: queue,
            preferences: makePreferences(),
            resolveHost: { _ in ["203.0.113.10"] } // TEST-NET-3 (RFC 5737) — публичный, не приватный
        )
        let link = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ"))

        let outcome = await tools.run(
            makeRequest(tool: "transcribe_url", arguments: ["url": .string(link.absoluteString)]),
            progress: { _ in }
        )

        guard case .text(let text, _) = outcome else {
            Issue.record("ожидался успешный текстовый исход, получено \(outcome)")
            return
        }
        #expect(text == "распознанный текст")
        guard case .link(let enqueuedLink) = queue.jobs.first?.source else {
            Issue.record("ожидалась задача со ссылочным источником")
            return
        }
        #expect(enqueuedLink == link)
    }

    // MARK: - Файл читает приложение, а не хелпер

    @Test("файл открывается процессом приложения через собственный fileOpener — не хелпером")
    func fileIsOpenedInProcess() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)

        let openedPaths = OpenedPathsRecorder()
        let queue = makeQueue(directory: directory, transcriber: StubTranscriber(text: "текст"))
        let tools = MCPTranscriptionTools(
            queue: queue,
            preferences: makePreferences(),
            fileOpener: { path in
                openedPaths.record(path)
                return open(path, O_RDONLY)
            }
        )

        _ = await tools.run(
            makeRequest(tool: "transcribe_file", arguments: ["path": .string(audioURL.path)]),
            progress: { _ in }
        )

        #expect(openedPaths.paths == [audioURL.path], "путь обязан открыть сам процесс приложения")
    }

    // MARK: - Доступ к файлам: границы по каталогам нет

    // Решение владельца продукта (2026-08-28): агент читает любой файл, доступный учётной
    // записи человека, и подтверждение остаётся только у разрушающих инструментов. Прежде
    // здесь стояли два теста на allowlist каталогов — «путь вне списка отклоняется до
    // открытия» и «подмена симлинка после открытия ловится verify». Оба проверяли механизм,
    // которого больше нет: задать список каталогов было негде, и единственным достижимым
    // режимом оказалось «спрашивать на каждый файл, всегда». Этот тест закрепляет то, что
    // пришло на их место, — иначе возврат проверки прошёл бы незамеченным.
    @Test("файл вне какого бы то ни было списка каталогов распознаётся без подтверждения")
    func fileAnywhereIsTranscribedWithoutConfirmation() async throws {
        let queueDirectory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: queueDirectory) }
        let elsewhere = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        let audioURL = elsewhere.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)

        let openedPaths = OpenedPathsRecorder()
        let queue = makeQueue(directory: queueDirectory, transcriber: StubTranscriber(text: "текст"))
        let tools = MCPTranscriptionTools(
            queue: queue,
            preferences: makePreferences(),
            fileOpener: { path in
                openedPaths.record(path)
                return open(path, O_RDONLY)
            }
        )

        let outcome = await tools.run(
            makeRequest(tool: "transcribe_file", arguments: ["path": .string(audioURL.path)]),
            progress: { _ in }
        )

        guard case .text = outcome else {
            Issue.record("файл вне любых каталогов обязан распознаваться, получено \(outcome)")
            return
        }
        #expect(openedPaths.paths == [audioURL.path])
    }

    @Test("несуществующий файл — честная ошибка, а не заявка на подтверждение")
    func missingFileFails() async throws {
        let queueDirectory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: queueDirectory) }
        let queue = makeQueue(directory: queueDirectory, transcriber: StubTranscriber(text: "текст"))
        let tools = MCPTranscriptionTools(
            queue: queue,
            preferences: makePreferences(),
            fileOpener: { path in open(path, O_RDONLY) }
        )

        let outcome = await tools.run(
            makeRequest(tool: "transcribe_file", arguments: ["path": .string("/nope/missing.caf")]),
            progress: { _ in }
        )

        guard case .failed = outcome else {
            Issue.record("несуществующий файл обязан давать ошибку, получено \(outcome)")
            return
        }
        #expect(queue.jobs.isEmpty)
    }

    // MARK: - MCPURLPolicy

    @Test("ссылка, резолвящаяся в приватный адрес, отклоняется MCPURLPolicy — до загрузки")
    func urlResolvingToPrivateAddressIsRejectedBeforeDownload() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let youtubeSource = NeverCalledYouTubeSource()
        let queue = makeQueue(
            directory: directory,
            transcriber: StubTranscriber(text: "текст"),
            youtubeAudioSource: youtubeSource
        )
        let tools = MCPTranscriptionTools(
            queue: queue,
            preferences: makePreferences(),
            resolveHost: { _ in ["127.0.0.1"] }
        )

        let outcome = await tools.run(
            makeRequest(tool: "transcribe_url", arguments: ["url": .string("https://youtu.be/dQw4w9WgXcQ")]),
            progress: { _ in }
        )

        guard case .failed(let error) = outcome else {
            Issue.record("ожидался failed, получено \(outcome)")
            return
        }
        #expect(error.message.localizedCaseInsensitiveContains("private"))
        #expect(youtubeSource.downloadCallCount == 0, "SSRF-отказ обязан случиться до сетевого обращения")
        #expect(queue.jobs.isEmpty)
    }
}
