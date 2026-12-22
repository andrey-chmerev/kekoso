//
//  MCPHistoryToolsTests.swift
//  KekosoTests
//

import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

/// Тесты обработчика четырёх инструментов чтения истории: `history_list`, `transcripts_list`,
/// `recordings_list`, `recording_get`.
///
/// Главная проверка сьюта — гейт: пока человек не включил доступ, ни один из четырёх не отдаёт
/// ничего и не открывает файл. Остальное — форма ответа, на которую агент будет опираться.
@MainActor
@Suite("Чтение истории через MCP (MCPHistoryTools)")
struct MCPHistoryToolsTests {
    private let clientInfo = MCPClientInfo(name: "test-agent", version: "1.0")

    private func makeRequest(tool: String, arguments: MCPValue = .object([:])) -> MCPWireRequest {
        MCPWireRequest(clientInfo: clientInfo, tool: tool, arguments: arguments, requestID: "req-1")
    }

    private func date(_ iso: String) throws -> Date {
        try #require(MCPHistoryLogic.date(from: iso, timeZone: TimeZone(identifier: "UTC") ?? .current))
    }

    private func makeTools(
        history: FakeTranscriptHistoryReader? = nil,
        transcripts: FakeFileTranscriptStore? = nil,
        recordings: FakeRecordingStore? = nil,
        accessEnabled: Bool = true
    ) -> MCPHistoryTools {
        MCPHistoryTools(
            history: history,
            transcripts: transcripts,
            recordings: recordings,
            isAccessEnabled: { accessEnabled }
        )
    }

    private func fields(of outcome: MCPToolOutcome) throws -> [String: MCPValue] {
        guard case .text(_, let structured) = outcome, case .object(let fields)? = structured else {
            Issue.record("ожидался успешный ответ со структурой, получено: \(outcome)")
            return [:]
        }
        return fields
    }

    // MARK: - Гейт доступа

    @Test("при выключенном тумблере все четыре инструмента отказывают и не читают диск")
    func disabledAccessRefusesEveryToolWithoutTouchingDisk() async throws {
        let history = FakeTranscriptHistoryReader()
        let transcripts = FakeFileTranscriptStore()
        let recordings = FakeRecordingStore()
        let tools = makeTools(
            history: history, transcripts: transcripts, recordings: recordings, accessEnabled: false
        )

        for tool in ["history_list", "transcripts_list", "recordings_list", "recording_get"] {
            let outcome = await tools.run(
                makeRequest(tool: tool, arguments: .object(["id": .string(UUID().uuidString)])),
                progress: { _ in }
            )
            guard case .denied(.disabled(let reason)) = outcome else {
                Issue.record("\(tool): ожидался отказ по выключенному тумблеру, получено \(outcome)")
                continue
            }
            // Отказ обязан называть саму настройку — иначе агенту нечего попросить у человека.
            #expect(reason.contains("MCP"))
            #expect(reason == MCPHistoryTools.accessDisabledReason)
        }

        #expect(history.readCount == 0, "выключенный тумблер обязан означать, что файл истории не открывался")
        #expect(transcripts.readCount == 0)
        #expect(recordings.readCount == 0)
    }

    @Test("обработчик отзывается ровно на свои четыре имени")
    func handlesExactlyItsFourTools() {
        let tools = makeTools()
        for name in ["history_list", "transcripts_list", "recordings_list", "recording_get"] {
            #expect(tools.canHandle(tool: name))
        }
        for name in ["transcribe_file", "vocabulary_list", "model_remove", "recordings_get"] {
            #expect(!tools.canHandle(tool: name))
        }
    }

    // MARK: - history_list

    @Test("история отдаётся свежими вперёд, с текстом, исходом и целевым приложением")
    func historyListReturnsNewestFirstWithDeliveryFacts() async throws {
        let history = FakeTranscriptHistoryReader()
        history.records = [
            TranscriptRecord(
                date: try date("2026-08-29T10:00:00Z"), text: "старое",
                outcome: .delivered, targetApplication: "Safari", duration: 3
            ),
            TranscriptRecord(
                date: try date("2026-08-30T10:00:00Z"), text: "свежее",
                outcome: .notDelivered(reason: "no input field")
            )
        ]

        let outcome = await makeTools(history: history).run(
            makeRequest(tool: "history_list"), progress: { _ in }
        )
        let fields = try fields(of: outcome)
        let entries = try #require(fields["entries"]?.array)

        #expect(entries.count == 2)
        #expect(entries.first?["text"]?.string == "свежее")
        #expect(entries.first?["outcome"]?.string == "notDelivered")
        #expect(entries.first?["failureReason"]?.string == "no input field")
        #expect(entries.last?["targetApplication"]?.string == "Safari")
        #expect(entries.last?["duration"]?.double == 3)
        #expect(fields["totalCount"]?.int == 2)
        #expect(fields["returnedCount"]?.int == 2)
    }

    @Test("limit и окно применяются, а полное число подошедших видно агенту")
    func historyListRespectsLimitAndWindow() async throws {
        let history = FakeTranscriptHistoryReader()
        history.records = try (1...5).map { day in
            TranscriptRecord(date: try date("2026-08-0\(day)T10:00:00Z"), text: "запись \(day)")
        }

        let outcome = await makeTools(history: history).run(
            makeRequest(tool: "history_list", arguments: .object([
                "limit": .int(2),
                "since": .string("2026-08-02T00:00:00Z"),
                "until": .string("2026-08-04T23:59:59Z")
            ])),
            progress: { _ in }
        )
        let fields = try fields(of: outcome)

        #expect(fields["returnedCount"]?.int == 2)
        #expect(fields["totalCount"]?.int == 3, "агент обязан видеть, что окно шире выданного среза")
        #expect(fields["entries"]?.array?.first?["text"]?.string == "запись 4")
    }

    @Test("негодный аргумент — ошибка с объяснением, а не молча подставленное умолчание")
    func historyListRejectsBadArguments() async {
        let outcome = await makeTools(history: FakeTranscriptHistoryReader()).run(
            makeRequest(tool: "history_list", arguments: .object(["limit": .int(0)])),
            progress: { _ in }
        )
        guard case .failed(let error) = outcome else {
            Issue.record("ожидалась ошибка аргумента, получено \(outcome)")
            return
        }
        #expect(error.message.contains("limit"))
    }

    @Test("сбой чтения диска — честная ошибка, а не пустая история")
    func historyListReportsReadFailure() async {
        let history = FakeTranscriptHistoryReader()
        history.errorToThrow = FakeStorageReadError()

        let outcome = await makeTools(history: history).run(
            makeRequest(tool: "history_list"), progress: { _ in }
        )
        guard case .failed(let error) = outcome else {
            Issue.record("ожидалась ошибка чтения, получено \(outcome)")
            return
        }
        #expect(error.message.contains("failed"))
    }

    @Test("несобравшееся хранилище — объяснение, а не крах и не пустой список")
    func missingStoreExplainsItself() async {
        let outcome = await makeTools(history: nil).run(
            makeRequest(tool: "history_list"), progress: { _ in }
        )
        guard case .failed(let error) = outcome else {
            Issue.record("ожидалось объяснение про недоступное хранилище, получено \(outcome)")
            return
        }
        #expect(error.message.contains("history"))
    }

    // MARK: - transcripts_list

    @Test("список расшифровок отдаёт превью и источник, но не полный текст")
    func transcriptsListReturnsPreviewsOnly() async throws {
        let store = FakeFileTranscriptStore()
        store.records = [
            FileTranscriptRecord(
                date: try date("2026-08-30T10:00:00Z"),
                source: .link(url: "https://youtu.be/x"),
                duration: 120, language: "ru",
                text: String(repeating: "с", count: 1000),
                segments: [FileTranscriptSegment(text: "с", startTime: 0, endTime: 1)]
            )
        ]

        let outcome = await makeTools(transcripts: store).run(
            makeRequest(tool: "transcripts_list"), progress: { _ in }
        )
        let entry = try #require(try fields(of: outcome)["entries"]?.array?.first)

        #expect(entry["source"]?["kind"]?.string == "link")
        #expect(entry["source"]?["value"]?.string == "https://youtu.be/x")
        #expect(entry["language"]?.string == "ru")
        #expect(entry["characterCount"]?.int == 1000)
        #expect(entry["preview"]?.string?.count == MCPHistoryLogic.previewLength + 1)
        #expect(entry["text"] == nil, "полный текст в списке не отдаётся — за ним идут с id")
        #expect(entry["segments"] == nil)
    }

    @Test("с id отдаётся одна расшифровка целиком, с сегментами")
    func transcriptsListWithIDReturnsFullRecord() async throws {
        let store = FakeFileTranscriptStore()
        let wanted = FileTranscriptRecord(
            date: try date("2026-08-30T10:00:00Z"),
            source: .file(path: "/tmp/meeting.m4a"),
            duration: 60, text: "полный текст",
            segments: [FileTranscriptSegment(text: "полный", startTime: 0, endTime: 1)]
        )
        store.records = [
            wanted,
            FileTranscriptRecord(date: try date("2026-08-31T10:00:00Z"), source: .file(path: "/tmp/b.m4a"),
                                 duration: 10, text: "другая")
        ]

        let outcome = await makeTools(transcripts: store).run(
            makeRequest(tool: "transcripts_list", arguments: .object(["id": .string(wanted.id.uuidString)])),
            progress: { _ in }
        )
        let fields = try fields(of: outcome)
        let entry = try #require(fields["entries"]?.array?.first)

        #expect(fields["returnedCount"]?.int == 1)
        #expect(entry["text"]?.string == "полный текст")
        #expect(entry["segments"]?.array?.count == 1)
        #expect(entry["source"]?["kind"]?.string == "file")
    }

    @Test("неизвестный и негодный id — разные внятные ошибки")
    func transcriptsListRejectsUnknownAndMalformedIDs() async throws {
        let store = FakeFileTranscriptStore()
        let missing = UUID().uuidString

        let unknown = await makeTools(transcripts: store).run(
            makeRequest(tool: "transcripts_list", arguments: .object(["id": .string(missing)])),
            progress: { _ in }
        )
        guard case .failed(let unknownError) = unknown else {
            Issue.record("ожидалась ошибка про отсутствующую запись, получено \(unknown)")
            return
        }
        #expect(unknownError.message.contains(missing))

        let malformed = await makeTools(transcripts: store).run(
            makeRequest(tool: "transcripts_list", arguments: .object(["id": .string("не-uuid")])),
            progress: { _ in }
        )
        guard case .failed(let malformedError) = malformed else {
            Issue.record("ожидалась ошибка про негодный id, получено \(malformed)")
            return
        }
        #expect(malformedError.message.contains("valid identifier"))
    }

    // MARK: - recordings_list и recording_get

    @Test("список созвонов отдаёт состояние, число реплик и превью, но не всю стенограмму")
    func recordingsListReturnsSummaries() async throws {
        let store = FakeRecordingStore()
        store.recordings = [
            CallRecording(
                startedAt: try date("2026-08-30T09:00:00Z"), duration: 1800,
                state: .transcribing(0.5),
                lines: [CallTranscriptLine(track: .microphone, text: "привет", startTime: 0, endTime: 1)],
                language: "ru"
            ),
            CallRecording(startedAt: try date("2026-08-31T09:00:00Z"), duration: 60, state: .failed("no audio"))
        ]

        let outcome = await makeTools(recordings: store).run(
            makeRequest(tool: "recordings_list"), progress: { _ in }
        )
        let fields = try fields(of: outcome)
        let recordings = try #require(fields["recordings"]?.array)

        #expect(recordings.count == 2)
        #expect(recordings.first?["state"]?.string == "failed")
        #expect(recordings.first?["failureReason"]?.string == "no audio")
        #expect(recordings.last?["state"]?.string == "transcribing")
        #expect(recordings.last?["progress"]?.double == 0.5)
        #expect(recordings.last?["lineCount"]?.int == 1)
        #expect(recordings.last?["language"]?.string == "ru")
        #expect(recordings.last?["preview"]?.string?.contains("привет") == true)
    }

    @Test("стенограмма созвона приходит с разделением сторон")
    func recordingGetReturnsSpeakerSeparatedTranscript() async throws {
        let store = FakeRecordingStore()
        let recording = CallRecording(
            startedAt: try date("2026-08-30T09:00:00Z"), duration: 120, state: .ready,
            lines: [
                CallTranscriptLine(track: .microphone, text: "мой вопрос", startTime: 0, endTime: 2),
                CallTranscriptLine(track: .system, text: "их ответ", startTime: 2, endTime: 5)
            ],
            language: "ru"
        )
        store.recordings = [recording]

        let outcome = await makeTools(recordings: store).run(
            makeRequest(tool: "recording_get", arguments: .object(["id": .string(recording.id.uuidString)])),
            progress: { _ in }
        )
        let fields = try fields(of: outcome)
        let lines = try #require(fields["lines"]?.array)

        #expect(fields["state"]?.string == "ready")
        #expect(lines.count == 2)
        #expect(lines.first?["track"]?.string == "microphone")
        #expect(lines.last?["track"]?.string == "system")
        #expect(lines.first?["startTime"]?.double == 0)
        // Текст — тот же, что человек копирует из раздела Recordings: второй формы стенограммы
        // в проекте не заводится.
        #expect(fields["text"]?.string == RecordingExportLogic.plainText(for: recording))
    }

    @Test("пустая лента объясняется словами, а не пустым текстом")
    func recordingGetExplainsEmptyTranscript() async throws {
        let store = FakeRecordingStore()
        let recording = CallRecording(
            startedAt: try date("2026-08-30T09:00:00Z"), duration: 30, state: .transcribing(0.1)
        )
        store.recordings = [recording]

        let outcome = await makeTools(recordings: store).run(
            makeRequest(tool: "recording_get", arguments: .object(["id": .string(recording.id.uuidString)])),
            progress: { _ in }
        )
        guard case .text(let text, _) = outcome else {
            Issue.record("ожидался текстовый ответ, получено \(outcome)")
            return
        }
        #expect(text.contains("no transcript lines"))
        #expect(text.contains("still being processed"))
    }

    @Test("recording_get без id — ошибка, называющая недостающий аргумент")
    func recordingGetRequiresID() async {
        let outcome = await makeTools(recordings: FakeRecordingStore()).run(
            makeRequest(tool: "recording_get"), progress: { _ in }
        )
        guard case .failed(let error) = outcome else {
            Issue.record("ожидалась ошибка про отсутствующий id, получено \(outcome)")
            return
        }
        #expect(error.message.contains("id"))
    }
}

// R20: оригинал и трасса перевода в history_list. Вынесено в `extension` по тому же доводу, что
// и `MCPConfirmationQueueRev21Tests.swift` — тело `struct` уже вплотную подошло к порогу
// `type_body_length`, а Swift Testing собирает suite из всех `extension` типа независимо от того,
// в каком месте файла они объявлены.
@MainActor
extension MCPHistoryToolsTests {
    @Test("запись с трассой перевода отдаёт originalText и translation, запись без трассы — без них")
    func historyListIncludesTranslationFieldsOnlyWhenPresent() async throws {
        let history = FakeTranscriptHistoryReader()
        history.records = [
            TranscriptRecord(
                date: try date("2026-08-30T10:00:00Z"), text: "translated",
                outcome: .delivered,
                originalText: "original",
                translation: TranslationTrace(
                    targetLanguage: "en", modelID: "openai/gpt-4o-mini", cost: 0.002, failureReason: nil
                )
            ),
            TranscriptRecord(
                date: try date("2026-08-29T10:00:00Z"), text: "plain", outcome: .delivered
            )
        ]

        let outcome = await makeTools(history: history).run(
            makeRequest(tool: "history_list"), progress: { _ in }
        )
        let fields = try fields(of: outcome)
        let entries = try #require(fields["entries"]?.array)

        let translated = try #require(entries.first { $0["text"]?.string == "translated" })
        #expect(translated["originalText"]?.string == "original")
        let translation = try #require(translated["translation"]?.object)
        #expect(translation["targetLanguage"]?.string == "en")
        #expect(translation["modelID"]?.string == "openai/gpt-4o-mini")
        #expect(translation["cost"]?.double == 0.002)

        let plain = try #require(entries.first { $0["text"]?.string == "plain" })
        #expect(plain["originalText"] == nil)
        #expect(plain["translation"] == nil)
    }
}
