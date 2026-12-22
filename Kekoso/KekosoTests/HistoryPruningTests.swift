//
//  HistoryPruningTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

@Suite("Уборка истории по сроку (HistoryPruning)")
struct HistoryPruningTests {
    private func makeTemporaryHistory() -> (history: TranscriptHistory, root: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("HistoryPruningTests-\(UUID().uuidString)", isDirectory: true)
        let fileURL = root.appendingPathComponent("history.jsonl", isDirectory: false)
        return (TranscriptHistory(fileURL: fileURL), root)
    }

    private func makeTemporaryFileStore() -> (store: FileTranscriptStore, root: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("HistoryPruningTests-\(UUID().uuidString)", isDirectory: true)
        let fileURL = root.appendingPathComponent("file-transcripts.jsonl", isDirectory: false)
        return (FileTranscriptStore(fileURL: fileURL), root)
    }

    private func fileRecord(at date: Date) -> FileTranscriptRecord {
        FileTranscriptRecord(
            date: date,
            source: .file(path: "/tmp/a.wav"),
            duration: 12,
            text: "текст",
            segments: []
        )
    }

    // MARK: - История диктовок

    @Test("удаляются только записи старше отсечки, остальные остаются на месте")
    func removesOnlyRecordsOlderThanCutoff() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
        let old = TranscriptRecord(date: cutoff.addingTimeInterval(-60), text: "старая")
        let onCutoff = TranscriptRecord(date: cutoff, text: "ровно на границе")
        let fresh = TranscriptRecord(date: cutoff.addingTimeInterval(60), text: "свежая")
        try history.append(old)
        try history.append(onCutoff)
        try history.append(fresh)

        let removed = try history.removeRecords(olderThan: cutoff)

        #expect(removed == 1)
        #expect(try history.readAll().map(\.text) == ["ровно на границе", "свежая"])
    }

    @Test("удалённые записи не возвращаются после перечитывания файла")
    func pruningSurvivesReopen() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
        try history.append(TranscriptRecord(date: cutoff.addingTimeInterval(-1), text: "старая"))
        try history.append(TranscriptRecord(date: cutoff.addingTimeInterval(1), text: "свежая"))

        _ = try history.removeRecords(olderThan: cutoff)
        let reopened = TranscriptHistory(fileURL: history.fileURL)

        #expect(try reopened.readAll().map(\.text) == ["свежая"])
    }

    @Test("нечего удалять — файл не трогается вовсе")
    func nothingToRemoveLeavesFileUntouched() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
        try history.append(TranscriptRecord(date: cutoff.addingTimeInterval(60), text: "свежая"))
        let before = try Data(contentsOf: history.fileURL)

        let removed = try history.removeRecords(olderThan: cutoff)

        #expect(removed == 0)
        #expect(try Data(contentsOf: history.fileURL) == before)
    }

    @Test("уборка пустой истории не ошибка и ничего не удаляет")
    func pruningEmptyHistoryIsNoop() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(try history.removeRecords(olderThan: Date()) == 0)
    }

    // MARK: - Расшифровки файлов

    @Test("расшифровки файлов чистятся по тому же правилу границы")
    func fileTranscriptsPrunedByTheSameRule() throws {
        let (store, root) = makeTemporaryFileStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
        try store.append(fileRecord(at: cutoff.addingTimeInterval(-1)))
        try store.append(fileRecord(at: cutoff))
        try store.append(fileRecord(at: cutoff.addingTimeInterval(1)))

        let removed = try store.removeRecords(olderThan: cutoff)

        #expect(removed == 1)
        #expect(try store.readAll().count == 2)
    }

    @Test("повреждённый файл расшифровок уборка не затирает — ошибка уходит наверх")
    func corruptedFileIsNotWipedByPruning() throws {
        let (store, root) = makeTemporaryFileStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Байты, которые не декодируются как UTF-8, — то же условие, что у `corruptedFile`.
        let garbage = Data([0xFF, 0xFE, 0xFD])
        try garbage.write(to: store.fileURL)

        #expect(throws: FileTranscriptStoreError.corruptedFile) {
            _ = try store.removeRecords(olderThan: Date())
        }
        #expect(try Data(contentsOf: store.fileURL) == garbage)
    }

    // MARK: - Настройка

    @Test("срок хранения по умолчанию — «вечно»: приложение не удаляет ничего, пока не попросят")
    func defaultRetentionIsForever() {
        let suiteName = "HistoryPruningTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Не удалось создать UserDefaults(suiteName:)")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(AppPreferences(defaults: defaults).historyRetention == .forever)
    }

    @Test("выбранный срок переживает перезапуск")
    func retentionSurvivesRestart() {
        let suiteName = "HistoryPruningTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Не удалось создать UserDefaults(suiteName:)")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        var preferences = AppPreferences(defaults: defaults)

        preferences.historyRetention = .sixMonths

        #expect(AppPreferences(defaults: defaults).historyRetention == .sixMonths)
    }

    @Test("мусор в настройке деградирует в «вечно», а не в удаление по догадке")
    func unknownRetentionDegradesToForever() {
        let suiteName = "HistoryPruningTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Не удалось создать UserDefaults(suiteName:)")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("every_other_tuesday", forKey: "historyRetention")

        #expect(AppPreferences(defaults: defaults).historyRetention == .forever)
    }
}
