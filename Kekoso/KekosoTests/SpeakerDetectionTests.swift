import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

@Suite("Разделение голосов в записях и медиафайлах")
struct SpeakerDetectionTests {
    private let raw = Transcript(text: "Привет да пока", segments: [
        Segment(text: "При", startTime: 0, endTime: 0.3),
        Segment(text: "вет", startTime: 0.3, endTime: 0.5),
        Segment(text: " да", startTime: 0.5, endTime: 0.8),
        Segment(text: " пока", startTime: 0.9, endTime: 1.2)
    ])
    private let turns = [
        VoiceInterval(voice: "b", start: 0.4, end: 0.9),
        VoiceInterval(voice: "a", start: 0, end: 0.4),
        VoiceInterval(voice: "a", start: 0.9, end: 1.2)
    ]

    @Test("Смена голоса внутри слова не режет его, вернувшийся голос сохраняет номер")
    func words() {
        let result = SpeakerLogic.attributed(raw, intervals: turns)
        #expect(result.text == raw.text)
        #expect(result.segments.map(\.speaker) == [1, 1, 2, 1])
        #expect(result.segments.map(\.startTime) == raw.segments.map(\.startTime))
    }

    @Test("Невалидный интервал и далёкая от речи метка не подменяют автора")
    func silence() {
        let intervals = [VoiceInterval(voice: "a", start: .nan, end: 2), VoiceInterval(voice: "b", start: 3, end: 4)]
        #expect(SpeakerLogic.attributed(raw, intervals: intervals) == raw)
        #expect(SpeakerLogic.attributed(raw, intervals: []) == raw)
    }

    @Test("Старые JSON читаются, неполные таймкоды не обрезают текст")
    func legacy() throws {
        let data = Data(#"{"text":"да","startTime":0,"endTime":1}"#.utf8)
        var segment = try JSONDecoder().decode(FileTranscriptSegment.self, from: data)
        #expect(segment.speaker == nil)
        #expect(segment.mcpValue["speakerID"] == nil)
        segment.speaker = 1
        #expect(SpeakerLogic.dialogue([segment], original: "да конечно") == "да конечно")
        let oldLine = Data(#"{"track":"system","text":"да","startTime":0,"endTime":1}"#.utf8)
        let line = try JSONDecoder().decode(CallTranscriptLine.self, from: oldLine)
        #expect(line.speakerLabel == RecordingTrack.system.speakerLabel)
    }

    @Test("Без паузы меняется собеседник, микрофон остаётся отдельной стороной")
    func call() throws {
        let segments = SpeakerLogic.attributed(raw, intervals: turns).segments.map(\.stored)
        let mic = FileTranscriptSegment(text: "я здесь", startTime: 2, endTime: 3)
        let lines = CallTranscriptMergeLogic.merge(microphone: [mic], system: segments)
        #expect(lines.map(\.speaker) == [1, 2, 1, nil])
        #expect(lines.last?.speakerLabel == RecordingTrack.microphone.speakerLabel)
        let recording = CallRecording(startedAt: Date(), duration: 3, state: .ready, lines: lines)
        for format in TranscriptExportLogic.Format.allCases {
            #expect(RecordingExportLogic.text(for: recording, format: format).contains("Speaker 2: да"))
        }
        #expect(MCPHistoryPayload.recording(recording).text.contains("Speaker 2"))
        let data = try JSONEncoder().encode(recording)
        #expect(try JSONDecoder().decode(CallRecording.self, from: data).lines == lines)
    }

    @Test("Экспорт, субтитры и MCP разделяют спикеров на границе слов")
    func export() {
        let segments = SpeakerLogic.attributed(raw, intervals: turns).segments.map(\.stored)
        let record = FileTranscriptRecord(source: .file(path: "test.mp4"), duration: 2,
                                          text: raw.text, segments: segments)
        #expect(record.dialogue == "Speaker 1: Привет\nSpeaker 2: да\nSpeaker 1: пока")
        for format in TranscriptExportLogic.Format.allCases {
            #expect(TranscriptExportLogic.text(for: record, format: format).contains("Speaker 2: да"))
        }
        #expect(TranscriptExportLogic.cues(from: record).map(\.start) == [0, 0.5, 0.9])
        #expect(MCPHistoryPayload.transcript(record).text.contains(record.dialogue))
        #expect(segments[2].mcpValue["speakerID"] == .int(2))
    }

    @Test("Включение общее для разделов и сохраняется, микрофон исключён")
    func settings() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let analyzer = StubAnalyzer(intervals: turns)
        let detection = SpeakerDetection(analyzer: analyzer, defaults: defaults)
        let url = URL(fileURLWithPath: "/tmp/example.mp4")
        #expect(detection.shouldAnalyze(.file(url)))
        #expect(detection.shouldAnalyze(.recording(id: UUID(), track: .system, url: url)))
        #expect(!detection.shouldAnalyze(.recording(id: UUID(), track: .microphone, url: url)))
        detection.setEnabled(false)
        #expect(!SpeakerDetection(analyzer: analyzer, defaults: defaults).enabled)
        detection.setEnabled(true)
        #expect(detection.enabled)
    }

    @Test("Нет модели или ошибка вычисления — текст остаётся доступен")
    func fallback() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let missing = SpeakerDetection(analyzer: StubAnalyzer(intervals: [], installed: false), defaults: defaults)
        let url = URL(fileURLWithPath: "/tmp/example.wav")
        #expect(missing.shouldAnalyze(.file(url)))
        let fallback = try await missing.process(raw, url: url) { _ in }
        #expect(missing.enabled && missing.message != nil)
        #expect(fallback == raw && !missing.installing)
        let failed = SpeakerDetection(analyzer: StubAnalyzer(intervals: []), defaults: defaults)
        let result = try await failed.process(raw, url: url) { _ in }
        #expect(result == raw)
        #expect(!failed.processing && failed.message != nil)
    }

    @Test("На чистой установке разделение включено, загрузка происходит только при первом задании")
    func firstUse() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let analyzer = DownloadingAnalyzer()
        let detection = SpeakerDetection(analyzer: analyzer, defaults: defaults)
        let url = URL(fileURLWithPath: "/tmp/example.mp4")
        #expect(detection.enabled && !detection.installed)
        _ = try await detection.process(Transcript(text: ""), url: url) { _ in }
        detection.setEnabled(false)
        _ = try await detection.process(raw, url: url) { _ in }
        #expect(analyzer.downloads == 0)
        detection.setEnabled(true)
        let result = try await detection.process(raw, url: url) { _ in }
        _ = try await detection.process(raw, url: url) { _ in }
        #expect(analyzer.downloads == 1)
        #expect(result.segments.first?.speaker == 1)
        #expect(detection.installed && !detection.installing)
    }

    @Test("Отмена во время анализа не превращается в успех без подписей")
    func cancellation() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let detection = SpeakerDetection(analyzer: StubAnalyzer(intervals: turns), defaults: defaults)
        let task = Task { @MainActor in
            try await detection.process(raw, url: URL(fileURLWithPath: "/tmp/example.wav")) { _ in }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!detection.processing && detection.message == nil)
    }

    @Test("Очередь сохраняет ровно те же метки, что получает вызывающий код")
    func queue() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("audio.caf")
        try writeAudioFixture(at: url, duration: 1.3)
        let store = FileTranscriptStore(fileURL: directory.appendingPathComponent("results.jsonl"))
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let queue = TranscriptionQueue(
            transcriber: SpeakerTranscriber(transcript: raw),
            speakerDetection: SpeakerDetection(analyzer: StubAnalyzer(intervals: turns), defaults: defaults),
            transcriptStore: store,
            queueStore: TranscriptionQueueStore(fileURL: directory.appendingPathComponent("jobs.json")),
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("media"))
        )
        let job = try #require(queue.enqueue(.file(url)))
        await waitUntil { queue.completionResults[job.id] != nil }
        guard case .finished(let result) = queue.completionResults[job.id] else {
            Issue.record("Очередь не вернула расшифровку")
            return
        }
        let record = try #require(store.readAll().first)
        #expect(record.segments == result.segments.map(\.stored))
        #expect(record.segments.map(\.speaker) == [1, 1, 2, 1])
    }
}

private nonisolated struct StubAnalyzer: SpeakerAnalyzing {
    let intervals: [VoiceInterval]
    var installed = true
    func install() async throws {}
    func analyze(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [VoiceInterval] {
        guard !intervals.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        progress(1)
        return intervals
    }
}

private struct SpeakerTranscriber: FileTranscribing {
    let transcript: Transcript
    func transcribe(fileAt fileURL: URL, language: ASRLanguage?,
                    progress: @escaping (Double) -> Void) async throws -> Transcript {
        progress(1)
        return transcript
    }
}

private nonisolated final class DownloadingAnalyzer: SpeakerAnalyzing, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var downloads: Int { lock.withLock { count } }
    var installed: Bool { downloads > 0 }

    func install() async throws { lock.withLock { count += 1 } }

    func analyze(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [VoiceInterval] {
        [VoiceInterval(voice: "a", start: 0, end: 2)]
    }
}
