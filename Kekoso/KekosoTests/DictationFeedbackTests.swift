import Foundation
import Testing
@testable import Kekoso

@MainActor
@Suite("Индикация диктовки и сравнение текста")
struct DictationFeedbackTests {
    nonisolated private struct Echo: DictationRewriting {
        func rewrite(_ text: String, mode: DictationMode) async throws -> String { text }
    }

    @Test("Вставка без обработки не проходит через этап ИИ")
    func plain() async {
        let rig = Rig()
        await rig.coordinator.beginRecording()
        #expect(rig.panel.profile?.provider == nil)
        await rig.coordinator.finishRecording()
        #expect(rig.panel.progress == [.transcribing, .pasting, .finished(pasted: true, rewrite: nil)])
        #expect(rig.history.appended.first?.rewrite == nil)
    }

    @Test("Успешная обработка без изменений и отказ вставки — независимые исходы")
    func deliveryFailure() async throws {
        let rig = Rig()
        var mode = DictationMode(name: "Базовый", prompt: "Правка")
        mode.provider = .codex
        mode.model = "example"
        rig.delivery.outcomeToReturn = .notDelivered(reason: .noFocusedTextField)
        rig.coordinator.makeRewriteSession = { _, _ in RewriteSession(mode: mode, rewriter: Echo()) }
        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()
        let record = try #require(rig.history.appended.first)
        #expect(record.originalText == record.text)
        #expect(record.rewrite?.succeeded == true)
        #expect(rig.panel.progress.last == .finished(pasted: false, rewrite: record.rewrite))
        #expect(rig.coordinator.activeSession == nil)
    }

    @Test("История переживает обновление исхода, а старые записи читаются без профиля")
    func history() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = TranscriptHistory(fileURL: root.appendingPathComponent("history.jsonl"))
        let old = TranscriptRecord(date: Date(timeIntervalSince1970: 1_700_000_000), text: "Старая запись")
        try history.append(old)
        let mode = DictationMode(name: "Профиль", prompt: "Секретная инструкция")
        let trace = RewriteTrace(mode: mode, seconds: 1.24, succeeded: true)
        let record = TranscriptRecord(text: "Текст.", originalText: "Текст", rewrite: trace)
        try history.append(record)
        try history.updateOutcome(id: record.id, outcome: .delivered, targetApplication: "Mail")
        let records = try history.readAll()
        #expect(records.first == old)
        #expect(records.last?.rewrite == trace)
        #expect(records.last?.outcome == .delivered)
        #expect(try !String(contentsOf: history.fileURL, encoding: .utf8).contains(mode.prompt))
    }

    @Test("Сравнение выделяет вставленную запятую, удалённое слово и составные символы")
    func differences() {
        let comma = RewriteChanges(original: "ввод и", result: "ввод, и")
        #expect(comma?.added == [4])
        #expect(comma?.removed.isEmpty == true)
        let deletion = RewriteChanges(original: "👩‍💻 ну да", result: "👩‍💻 да")
        #expect(deletion?.removed.count == 3)
        #expect(deletion?.added.isEmpty == true)
        let large = String(repeating: "а", count: 8_500)
        #expect(RewriteChanges(original: large, result: large) == nil)
    }
}
