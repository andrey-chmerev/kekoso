//
//  TranscriptHistoryTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

@Suite("История расшифровок (TranscriptHistory)")
struct TranscriptHistoryTests {
    /// Создаёт хранилище на временном файле внутри `NSTemporaryDirectory()` — реальный
    /// `~/Library/Application Support` в тестах не трогаем. Возвращает пару (хранилище,
    /// корневой каталог для последующей уборки).
    private func makeTemporaryHistory() -> (history: TranscriptHistory, root: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("TranscriptHistoryTests-\(UUID().uuidString)", isDirectory: true)
        let fileURL = root.appendingPathComponent("history.jsonl", isDirectory: false)
        return (TranscriptHistory(fileURL: fileURL), root)
    }

    @Test("append пишет запись, и она читается обратно тем же экземпляром")
    func appendThenReadReturnsSameRecord() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let record = TranscriptRecord(
            date: Date(timeIntervalSince1970: 1_700_000_000),
            text: "привет мир"
        )

        try history.append(record)
        let records = try history.readAll()

        #expect(records == [record])
    }

    @Test("запись переживает перезапуск: новый экземпляр на том же файле читает то же самое")
    func recordSurvivesRestart() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let record = TranscriptRecord(
            date: Date(timeIntervalSince1970: 1_700_000_100),
            text: "текст переживший перезапуск"
        )
        try history.append(record)

        // Имитация перезапуска приложения — новый экземпляр хранилища на том же пути.
        let restarted = TranscriptHistory(fileURL: history.fileURL)
        let records = try restarted.readAll()

        #expect(records == [record])
    }

    @Test("несколько append сохраняют порядок и все записи")
    func multipleAppendsPreserveOrder() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = TranscriptRecord(date: Date(timeIntervalSince1970: 1), text: "первая")
        let second = TranscriptRecord(date: Date(timeIntervalSince1970: 2), text: "вторая")
        let third = TranscriptRecord(date: Date(timeIntervalSince1970: 3), text: "третья")

        try history.append(first)
        try history.append(second)
        try history.append(third)
        let records = try history.readAll()

        #expect(records == [first, second, third])
    }

    @Test("битая строка в середине файла пропускается, остальные записи читаются")
    func corruptedLineInMiddleIsSkipped() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = TranscriptRecord(date: Date(timeIntervalSince1970: 1), text: "до порчи")
        let third = TranscriptRecord(date: Date(timeIntervalSince1970: 3), text: "после порчи")
        try history.append(first)

        // Намеренно портим файл: дописываем недописанную/битую JSON-строку в середину,
        // имитируя аварийное завершение процесса посреди записи.
        let handle = try FileHandle(forWritingTo: history.fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"id\":\"not-valid-json\n".utf8))
        try handle.close()

        try history.append(third)
        let records = try history.readAll()

        #expect(records == [first, third])
    }

    @Test("readAll на несуществующем файле возвращает пустой список, а не падает")
    func readAllOnMissingFileReturnsEmpty() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }

        let records = try history.readAll()

        #expect(records.isEmpty)
    }

    @Test("updateOutcome находит запись по id и обновляет исход и целевое приложение")
    func updateOutcomeFindsRecordById() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = TranscriptRecord(date: Date(timeIntervalSince1970: 10), text: "вставить меня")
        let other = TranscriptRecord(date: Date(timeIntervalSince1970: 20), text: "не трогать")
        try history.append(target)
        try history.append(other)

        try history.updateOutcome(id: target.id, outcome: .delivered, targetApplication: "Notes")
        let records = try history.readAll()

        let updated = try #require(records.first { $0.id == target.id })
        #expect(updated.outcome == .delivered)
        #expect(updated.targetApplication == "Notes")

        let untouched = try #require(records.first { $0.id == other.id })
        #expect(untouched.outcome == .pending)
        #expect(untouched.targetApplication == nil)
    }

    @Test("updateOutcome с причиной недоставки сохраняет причину")
    func updateOutcomeStoresNotDeliveredReason() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let record = TranscriptRecord(date: Date(timeIntervalSince1970: 30), text: "потерянный текст")
        try history.append(record)

        try history.updateOutcome(id: record.id, outcome: .notDelivered(reason: "нет активного поля ввода"))
        let records = try history.readAll()

        let updated = try #require(records.first { $0.id == record.id })
        #expect(updated.outcome == .notDelivered(reason: "нет активного поля ввода"))
    }

    @Test("updateOutcome для несуществующего id бросает recordNotFound")
    func updateOutcomeThrowsForUnknownId() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let unknownID = UUID()

        #expect(throws: TranscriptHistoryError.recordNotFound(unknownID)) {
            try history.updateOutcome(id: unknownID, outcome: .delivered)
        }
    }

    @Test("новая запись по умолчанию создаётся с исходом pending")
    func newRecordDefaultsToPendingOutcome() {
        let record = TranscriptRecord(text: "черновой текст")

        #expect(record.outcome == .pending)
        #expect(record.targetApplication == nil)
        #expect(record.duration == nil)
    }

    @Test("длительность реплики пишется и читается обратно")
    func durationSurvivesRoundTrip() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let record = TranscriptRecord(text: "раз два три", duration: 4.5)

        try history.append(record)

        #expect(try history.readAll().first?.duration == 4.5)
    }

    @Test("записи без поля длительности читаются, а не теряются")
    func recordsWithoutDurationFieldStillRead() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let record = TranscriptRecord(
            date: Date(timeIntervalSince1970: 1_700_000_000),
            text: "старая запись",
            outcome: .delivered
        )

        try history.append(record)

        // Ключа `duration` в файле нет вовсе — ровно так лежат записи, сделанные версиями до
        // его появления. Чтение обязано их принимать.
        let raw = try String(contentsOf: history.fileURL, encoding: .utf8)
        #expect(raw.contains("duration") == false)
        #expect(try history.readAll() == [record])
    }

    @Test("строка старого формата без originalText/translation читается readAll")
    func recordsWithoutTranslationFieldsStillRead() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        // Строка ровно в формате, в каком лежали записи до появления перевода: ни
        // originalText, ни translation в JSON нет вовсе.
        // Исход — в форме синтезированного `Codable` для enum с associated values
        // (`{"pending":{}}`), именно так его писали старые версии.
        let line = """
        {"id":"\(id.uuidString)","date":1700000000,"text":"старая запись","outcome":{"pending":{}}}\n
        """
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try line.data(using: .utf8)?.write(to: history.fileURL)

        let records = try history.readAll()

        let record = try #require(records.first)
        #expect(record.id == id)
        #expect(record.originalText == nil)
        #expect(record.translation == nil)
    }

    @Test("запись с оригиналом и трассой перевода переживает append → readAll без потерь")
    func translationTraceSurvivesRoundTrip() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let trace = TranslationTrace(
            targetLanguage: "en",
            modelID: "openrouter/free",
            cost: 0.0012,
            failureReason: nil
        )
        // Фиксированная дата, как в соседних тестах: `Date()` несёт доли секунды, которые
        // JSON округляет, и сравнение записей флапало бы на ровном месте.
        let record = TranscriptRecord(
            date: Date(timeIntervalSince1970: 1_700_000_000),
            text: "translated text",
            originalText: "оригинальный текст",
            translation: trace
        )

        try history.append(record)
        let records = try history.readAll()

        #expect(records == [record])
        #expect(records.first?.originalText == "оригинальный текст")
        #expect(records.first?.translation == trace)
    }

    @Test("nil originalText и translation не попадают в JSON записи")
    func nilTranslationFieldsAreOmittedFromJSON() throws {
        let (history, root) = makeTemporaryHistory()
        defer { try? FileManager.default.removeItem(at: root) }
        let record = TranscriptRecord(text: "без перевода")

        try history.append(record)

        let raw = try String(contentsOf: history.fileURL, encoding: .utf8)
        #expect(raw.contains("originalText") == false)
        #expect(raw.contains("translation") == false)
    }
}
