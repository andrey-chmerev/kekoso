import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

@MainActor
@Suite("Имена и память голосов в созвонах")
struct SpeakerMemoryTests {
    @Test("Аватар использует не более двух инициалов, сохраняя порядок имени")
    func initials() {
        #expect(SavedVoicesView.initials("Марс") == "М")
        #expect(SavedVoicesView.initials(" Первый  Второй Третий ") == "ПВ")
        #expect(SavedVoicesView.initials("ёлка сосна") == "ЁС")
    }

    private let line = CallTranscriptLine(track: .system, text: "Добрый день", startTime: 0, endTime: 10, speaker: 7)

    @Test("Слишком короткий и смешанный образцы не годятся для запоминания")
    func quality() {
        let turns = [VoiceInterval(voice: "x", start: 0, end: 5, embedding: [1, 0])]
        #expect(VoiceMatching.samples(lines: [line], intervals: turns).isEmpty)
        let mixed = [VoiceInterval(voice: "x", start: 0, end: 7, embedding: [1, 0]),
                     VoiceInterval(voice: "y", start: 7, end: 10, embedding: [0, 1])]
        #expect(VoiceMatching.samples(lines: [line], intervals: mixed).isEmpty)
    }

    @Test("Неоднозначные совпадения остаются без имени даже при высоком сходстве")
    func ambiguity() {
        let one = RememberedVoice(id: UUID(), name: "Иван", vector: [1, 0], recordingID: UUID(), speaker: 7)
        let two = RememberedVoice(id: UUID(), name: "Илья", vector: [0.96, 0.28], recordingID: UUID(), speaker: 2)
        #expect(VoiceMatching.matches([1: [1, 0]], profiles: [one, two]).isEmpty)
        #expect(VoiceMatching.matches([1: [1, 0], 2: [0.96, 0.28]], profiles: [one]).isEmpty)
        #expect(VoiceMatching.matches([1: [0, 1]], profiles: [one]).isEmpty)
        #expect(VoiceMatching.matches([1: [0.96, 0.28]], profiles: [one])[1]?.name == "Иван")
    }

    @Test("Повреждённая библиотека не перезаписывается")
    func corruption() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("voices.json")
        try Data([1]).write(to: file)
        let library = VoiceLibrary(file: file)
        #expect(throws: VoiceError.self) { try library.persist([]) }
        #expect(try Data(contentsOf: file) == Data([1]))
    }

    @Test("MCP требует оба разрешения и не отдаёт векторы. Удаление подтверждается в приложении")
    func agent() async throws {
        let env = try Setup()
        defer { env.cleanup() }
        env.preferences.mcpEnabled = true
        env.preferences.mcpHistoryAccess = true
        let args: [String: MCPValue] = [
            "recording_id": .string(env.id.uuidString), "speaker": .int(7), "name": "Мария"
        ]
        guard case .denied = await env.run("speaker_assign", args) else { Issue.record("Нет отказа"); return }
        env.preferences.mcpSpeakerAccess = true
        guard case .text = await env.run("speaker_assign", args) else { Issue.record("Нет имени"); return }
        #expect(env.library.profiles.isEmpty)
        let current = try #require(env.calls.recordings.first)
        #expect(RecordingExportLogic.plainText(for: current).contains("Мария: Добрый день"))
        #expect(current.lines.last?.speakerLabel == "You")
        var saved = args
        saved["remember"] = true
        guard case .text(let text, _) = await env.run("speaker_assign", saved) else {
            Issue.record("Голос не сохранён")
            return
        }
        #expect(!text.contains("vector") && !text.contains("embedding") && text.contains("Мария"))
        let voice = try #require(VoiceLibrary(file: env.file).profiles.first)
        let forget: [String: MCPValue] = ["id": .string(voice.id.uuidString)]
        guard case .awaitingConfirmation(let id, _) = await env.run("speaker_forget", forget) else {
            Issue.record("Нет запроса подтверждения")
            return
        }
        #expect(env.library.profiles.count == 1)
        try env.confirmations.confirm(id: id)
        #expect(env.library.profiles.isEmpty)
        #expect(env.calls.recordings.first?.lines.first?.speakerName == "Мария")
        env.preferences.mcpHistoryAccess = false
        guard case .denied = await env.run("speakers_list", [:]) else { Issue.record("Нет отказа"); return }
    }

    @Test("В следующем звонке номер другой, имя определяется по голосу")
    func newCall() async throws {
        let env = try Setup()
        defer { env.cleanup() }
        try await env.calls.assignSpeaker(7, in: env.id, name: "Наташа", remember: true)
        let next = UUID()
        let detection = try #require(env.calls.speakerDetection)
        _ = try await detection.intervals(for: next, url: env.file)
        var newLine = line
        newLine.speaker = 2
        let result = env.calls.identified([newLine], for: next)
        #expect(result.first?.speakerName == "Наташа")
        #expect(result.first?.speaker == 2)
        #expect(env.library.profiles.count == 1)
    }

    @Test("При отзыве разрешения во время операции имя и профиль не записываются")
    func revoked() async throws {
        let env = try Setup()
        defer { env.cleanup() }
        await #expect(throws: VoiceError.self) {
            try await env.calls.assignSpeaker(7, in: env.id, name: "Юра", remember: true, permitted: { false })
        }
        #expect(env.calls.recordings.first?.lines.first?.speakerName == nil)
        #expect(env.library.profiles.isEmpty)
    }

    @Test("Просмотр системной дорожки берёт имя из звонка, сохранённый текст остаётся прежним")
    func track() async throws {
        let env = try Setup()
        defer { env.cleanup() }
        let url = env.calls.store.trackURL(for: env.id, track: .system)
        let store = env.calls.queue.transcriptStore
        let file = FileTranscriptRecord(source: .file(path: url.path), duration: 10, text: line.text, segments: [
            FileTranscriptSegment(text: "Добрый", startTime: 0, endTime: 4),
            FileTranscriptSegment(text: " день", startTime: 4, endTime: 10)
        ])
        try store.append(file)
        try store.append(FileTranscriptRecord(source: .file(path: "other"), duration: 9, text: "Другое"))
        try await env.calls.assignSpeaker(7, in: env.id, name: "Лена", remember: false)
        let result = try await TranscriptExportLogic.load(.recording(id: env.id, track: .system, url: url),
                                                          store: store, calls: env.calls.store)
        #expect(result?.dialogue == "Лена: Добрый день")
        #expect(try store.latest(for: file.source)?.text == line.text)
    }
}

private nonisolated struct VoiceAnalyzerStub: SpeakerAnalyzing {
    let installed = true
    func install() async throws {}
    func analyze(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [VoiceInterval] {
        [VoiceInterval(voice: "S2", start: 0, end: 10, embedding: [3, 4])]
    }
}

@MainActor
private final class Setup {
    let dir: URL
    let file: URL
    let id: UUID
    let library: VoiceLibrary
    let calls: CallRecordingCoordinator
    let confirmations = MCPConfirmationQueue(vocabulary: FakeVocabularyEditor(), modelStore: FakeModelStore())
    var preferences: AppPreferences
    let defaults: UserDefaults

    init() throws {
        dir = try makeScratchDirectory()
        file = dir.appendingPathComponent("voices.json")
        library = VoiceLibrary(file: file)
        let store = RecordingStore(rootURL: dir.appendingPathComponent("recordings"))
        let call = CallRecording(startedAt: Date(), duration: 12, state: .ready, lines: [
            CallTranscriptLine(track: .system, text: "Добрый день", startTime: 0, endTime: 10, speaker: 7),
            CallTranscriptLine(track: .microphone, text: "Да", startTime: 11, endTime: 12)
        ])
        id = call.id
        try store.save(call)
        defaults = try #require(UserDefaults(suiteName: call.id.uuidString))
        preferences = AppPreferences(defaults: defaults)
        let detector = SpeakerDetection(analyzer: VoiceAnalyzerStub(), defaults: defaults, voices: library)
        let queue = TranscriptionQueue(
            transcriber: StubTranscriber(text: ""), speakerDetection: detector,
            transcriptStore: FileTranscriptStore(fileURL: dir.appendingPathComponent("file.jsonl")),
            queueStore: TranscriptionQueueStore(fileURL: dir.appendingPathComponent("queue.json")),
            mediaStorage: TemporaryMediaStorage(baseDirectory: dir.appendingPathComponent("tmp"))
        )
        calls = CallRecordingCoordinator(capture: ProcessTapRecorder(), store: store, queue: queue)
    }

    func run(_ tool: String, _ args: [String: MCPValue]) async -> MCPToolOutcome {
        let tools = MCPSpeakerTools(preferences: preferences, confirmations: confirmations, coordinator: { self.calls })
        let request = MCPWireRequest(clientInfo: .init(name: "test", version: "1"), tool: tool,
                                     arguments: .object(args), requestID: "req")
        return await tools.run(request, progress: { _ in })
    }

    func cleanup() {
        defaults.removePersistentDomain(forName: id.uuidString)
        try? FileManager.default.removeItem(at: dir)
    }
}
