//
//  MCPTranscriptionToolsFailureTests.swift
//  KekosoTests
//

import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

/// Отказы и долгие исходы `MCPTranscriptionTools` — вынесены из `MCPTranscriptionToolsTests`
/// отдельным файлом по той же причине, что и `TranscriptionQueueDictationTests` рядом с
/// `TranscriptionQueueTests` (см. её doc-комментарий): тот сьют уже стоит у верхней границы
/// `type_body_length`. Фабрики стенда продублированы намеренно — они короче, чем отдельный
/// общий файл ради пяти тестов.
@MainActor
@Suite("MCPTranscriptionTools — неустановленная модель, отказы YouTube, диктовка, лимит вывода")
struct MCPTranscriptionToolsFailureTests {
    private let clientInfo = MCPClientInfo(name: "test-agent", version: "1.0")

    // MARK: - Фабрики стенда

    private func makePreferences() -> AppPreferences {
        let suiteName = "MCPTranscriptionToolsFailureTests.\(UUID().uuidString)"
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

    // MARK: - Неустановленная модель

    @Test("неустановленная модель приходит как failed-исход с текстом «поставьте модель», не протокольной ошибкой")
    func missingModelSurfacesAsFailedNotProtocolError() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)

        let queue = makeQueue(directory: directory, transcriber: ModelNotInstalledTranscriber())
        let tools = MCPTranscriptionTools(
            queue: queue,
            preferences: makePreferences()
        )

        let outcome = await tools.run(
            makeRequest(tool: "transcribe_file", arguments: ["path": .string(audioURL.path)]),
            progress: { _ in }
        )

        guard case .failed(let error) = outcome else {
            Issue.record("ожидался MCPToolOutcome.failed (мапится в isError: true), получено \(outcome)")
            return
        }
        #expect(error.message.localizedCaseInsensitiveContains("install"))
        #expect(error.message.localizedCaseInsensitiveContains("model"))
    }

    // MARK: - Одиннадцать отказов YouTubeAudioSourceError

    @Test("одиннадцать типизированных отказов YouTubeAudioSourceError доезжают каждый со своим текстом")
    func allYouTubeErrorsSurfaceWithDistinctText() async throws {
        let errors: [YouTubeAudioSourceError] = [
            .invalidLink,
            .videoUnavailable,
            .videoPrivate,
            .ageRestricted,
            .liveStream,
            .membersOnly,
            .regionBlocked,
            .noAudioStream,
            .damagedDownload,
            .network(reason: "offline"),
            .extraction(reason: "boom")
        ]
        #expect(errors.count == 11)

        var messages: [String] = []
        for error in errors {
            let directory = try makeScratchDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let youtubeSource = FailingYouTubeSource(error: error)
            let queue = makeQueue(
                directory: directory,
                transcriber: StubTranscriber(text: "текст"),
                youtubeAudioSource: youtubeSource
            )
            let tools = MCPTranscriptionTools(
                queue: queue,
                preferences: makePreferences(),
                resolveHost: { _ in ["203.0.113.10"] }
            )

            let outcome = await tools.run(
                makeRequest(tool: "transcribe_url", arguments: ["url": .string("https://youtu.be/dQw4w9WgXcQ")]),
                progress: { _ in }
            )

            guard case .failed(let toolError) = outcome else {
                Issue.record("ожидался failed для \(error), получено \(outcome)")
                continue
            }
            #expect(toolError.message == YouTubeFailureText.message(for: error))
            messages.append(toolError.message)
        }

        // Каждый отказ даёт свой текст — ни один не схлопнут в общее «не удалось скачать»
        // (тем же правилом, что и `TranscribeViewLogicTests.distinctYouTubeFailuresHaveDistinctTexts`).
        #expect(Set(messages).count == messages.count)
    }

    // MARK: - Вытеснение диктовкой

    @Test("вытеснение диктовкой доходит до агента как прогресс «ожидание: диктовка», а не зависание")
    func dictationPreemptionReachesProgressAsWaiting() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)

        let gate = ToolsGate()
        let appState = AppState()
        let queue = makeQueue(
            directory: directory,
            transcriber: GatedStubTranscriber(gate: gate),
            appState: appState
        )
        let tools = MCPTranscriptionTools(
            queue: queue,
            preferences: makePreferences()
        )

        let collector = ProgressCollector()
        let runTask = Task {
            await tools.run(
                makeRequest(tool: "transcribe_file", arguments: ["path": .string(audioURL.path)]),
                progress: { event in collector.record(event) }
            )
        }

        await waitUntil { queue.jobs.first?.state.isActive == true }
        appState.recordingState = .recording
        await waitUntil { queue.jobs.first?.state == .waiting }
        await waitUntil { collector.events.contains { $0.message == "Waiting: dictation in progress" } }

        appState.recordingState = .idle
        await gate.open()

        let outcome = await runTask.value
        guard case .text = outcome else {
            Issue.record("после паузы задача обязана честно доехать до успешного исхода, получено \(outcome)")
            return
        }
    }

    // MARK: - MCPOutputLimit

    @Test("длинный результат оформляется через MCPOutputLimit — честное усечение с меткой")
    func longTranscriptIsShapedThroughOutputLimit() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)

        // Запас намного больше самой пометки усечения — иначе `text.count < hugeText.count`
        // ниже сравнивал бы усечённый текст с добавленной пометкой против исходного, едва
        // превысившего потолок, и пометка сама по себе оказалась бы длиннее выигрыша от среза.
        // Хвост — уникальный маркер, а не то же самое "a", что и голова: это единственный
        // способ доказать, что путь ведёт именно к полному тексту (REV-19), а не к чему попало —
        // усечённая по одним "a" строка "доказала" бы это и с пустым файлом.
        let tailMarker = "END-OF-TRANSCRIPT-\(UUID().uuidString)"
        let hugeText = String(repeating: "a", count: MCPOutputLimit.maxCharacters + 10_000) + tailMarker
        let queue = makeQueue(directory: directory, transcriber: StubTranscriber(text: hugeText))
        let tools = MCPTranscriptionTools(
            queue: queue,
            preferences: makePreferences()
        )

        let outcome = await tools.run(
            makeRequest(tool: "transcribe_file", arguments: ["path": .string(audioURL.path)]),
            progress: { _ in }
        )

        guard case .text(let text, let structured) = outcome else {
            Issue.record("ожидался text-исход, получено \(outcome)")
            return
        }
        #expect(text.contains("TRUNCATED"))
        #expect(text.count < hugeText.count)
        // Хвост срезан из показанного текста — если бы маркер сюда попал, дочитывать по пути
        // было бы нечего, и тест ничего не проверял бы.
        #expect(!text.contains(tailMarker))
        guard case .object(let fields) = structured else {
            Issue.record("ожидался structuredContent с фактами усечения")
            return
        }
        #expect(fields["truncated"]?.bool == true)
        #expect(fields["originalLength"]?.int == hugeText.count)

        // REV-19: агент обязан суметь реально дочитать хвост по возвращённому пути, а не
        // просто получить непустую строку. Путь — рабочий файл, а не путь-заглушка.
        guard let transcriptPath = fields["transcriptPath"]?.string else {
            Issue.record("нет transcriptPath: хвост длинной расшифровки недостижим (REV-19)")
            return
        }
        let savedText = try String(contentsOf: URL(fileURLWithPath: transcriptPath), encoding: .utf8)
        #expect(savedText == hugeText, "путь обязан вести к полному тексту, включая срезанный хвост")
        #expect(savedText.hasSuffix(tailMarker))
    }

    @Test("короткий результат не получает transcriptPath — путь появляется только при усечении")
    func shortTranscriptHasNoTranscriptPath() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)

        let queue = makeQueue(directory: directory, transcriber: StubTranscriber(text: "короткий текст"))
        let tools = MCPTranscriptionTools(
            queue: queue,
            preferences: makePreferences()
        )

        let outcome = await tools.run(
            makeRequest(tool: "transcribe_file", arguments: ["path": .string(audioURL.path)]),
            progress: { _ in }
        )

        guard case .text(let text, let structured) = outcome else {
            Issue.record("ожидался text-исход, получено \(outcome)")
            return
        }
        #expect(text == "короткий текст")
        guard case .object(let fields) = structured else {
            Issue.record("ожидался structuredContent даже без усечения — сегменты расшифровки")
            return
        }
        #expect(fields["transcriptPath"] == nil)
        #expect(fields["truncated"] == nil)
    }

    // MARK: - Отмена вызова останавливает саму работу (REV-7)

    @Test("отмена объемлющего Task реально останавливает распознавание — задача очереди уходит в .cancelled")
    func callCancellationStopsQueueJob() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)

        let gate = ToolsGate()
        let queue = makeQueue(directory: directory, transcriber: GatedStubTranscriber(gate: gate))
        let tools = MCPTranscriptionTools(
            queue: queue,
            preferences: makePreferences()
        )

        // Тот же приём, каким мостик отмены реально оборачивает вызов инструмента
        // (`AppEnvironment+MCP.swift`, `makeMCPRequestHandler`): объемлющий `Task`, а не прямой
        // `await` — иначе отменять было бы просто нечего.
        let runTask = Task {
            await tools.run(
                makeRequest(tool: "transcribe_file", arguments: ["path": .string(audioURL.path)]),
                progress: { _ in }
            )
        }

        await waitUntil { queue.jobs.first?.state.isActive == true }
        runTask.cancel()

        // Задача очереди обязана реально остановиться — не только ответ агенту обязан
        // замолчать (это уже держит транспорт), а Neural Engine обязан перестать её молотить.
        // `GatedStubTranscriber` без этого условия молотил бы вхолостую до `gate.open()`,
        // которого этот тест никогда не вызывает.
        await waitUntil { queue.jobs.first?.state == .cancelled }

        let outcome = await runTask.value
        guard case .failed(let error) = outcome else {
            Issue.record("ожидался failed-исход отменённого вызова, получено \(outcome)")
            return
        }
        #expect(error.message.localizedCaseInsensitiveContains("cancel"))
    }

    // MARK: - Регулярный прогресс (R7)

    @Test("прогресс распознавания идёт регулярно, не одним финальным скачком (R7)")
    func progressArrivesRegularlyNotOnlyAtTheEnd() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: audioURL)

        let queue = makeQueue(
            directory: directory,
            transcriber: TickingTranscriber(ticks: [0.25, 0.5, 0.75, 1.0], text: "текст")
        )
        let tools = MCPTranscriptionTools(
            queue: queue,
            preferences: makePreferences()
        )

        let collector = ProgressCollector()
        let outcome = await tools.run(
            makeRequest(tool: "transcribe_file", arguments: ["path": .string(audioURL.path)]),
            progress: { event in collector.record(event) }
        )

        guard case .text = outcome else {
            Issue.record("ожидался успешный исход, получено \(outcome)")
            return
        }
        let runningEvents = collector.events.filter { $0.message == "Transcribing" }
        #expect(runningEvents.count >= 2, "прогресс обязан приходить больше одного раза, а не только в конце")
        let fractions = runningEvents.map(\.fraction)
        #expect(fractions == fractions.sorted(), "доля выполнения не должна идти назад")
    }
}

// MARK: - Вспомогательное

/// `private`, а не общее расширение в стенде: несколько сьютов проекта (`TemporaryMediaStorageTests`,
/// `TranscriptionQueueCompletionTests`) уже заводят точно такое же файл-приватное расширение —
/// нешаренное между файлами `private extension` того же имени и сигнатуры не конфликтует, а
/// внутримодульное (без `private`) конфликтовало бы с ними как повторное объявление.
private extension JobState {
    var isActive: Bool {
        switch self {
        case .preparing, .running: return true
        case .waiting, .done, .failed, .cancelled: return false
        }
    }
}
