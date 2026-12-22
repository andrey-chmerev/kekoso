//
//  FileTranscriptStoreTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

@Suite("Хранилище расшифровок файлов (FileTranscriptStore)")
struct FileTranscriptStoreTests {
    /// Создаёт хранилище на временном файле внутри `NSTemporaryDirectory()` — реальный
    /// `~/Library/Application Support` в тестах не трогаем. Рядом лежит путь к `history.jsonl`
    /// в том же каталоге — чтобы проверять, что `FileTranscriptStore` его не трогает.
    /// Временное окружение одного теста: само хранилище, путь к соседнему `history.jsonl`
    /// и корневой каталог, который тест обязан за собой убрать.
    private struct TemporaryStore {
        let store: FileTranscriptStore
        let historyFileURL: URL
        let root: URL
    }

    private func makeTemporaryStore() -> TemporaryStore {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("FileTranscriptStoreTests-\(UUID().uuidString)", isDirectory: true)
        let fileURL = root.appendingPathComponent("file-transcripts.jsonl", isDirectory: false)
        let historyFileURL = root.appendingPathComponent("history.jsonl", isDirectory: false)
        return TemporaryStore(store: FileTranscriptStore(fileURL: fileURL), historyFileURL: historyFileURL, root: root)
    }

    private func makeSegments() -> [FileTranscriptSegment] {
        [
            FileTranscriptSegment(text: "привет", startTime: 0, endTime: 0.5),
            FileTranscriptSegment(text: "мир", startTime: 0.5, endTime: 1.1)
        ]
    }

    @Test("append пишет запись, и она читается обратно тем же экземпляром")
    func appendThenReadReturnsSameRecord() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        let root = environment.root
        defer { try? FileManager.default.removeItem(at: root) }
        let record = FileTranscriptRecord(
            date: Date(timeIntervalSince1970: 1_700_000_000),
            source: .file(path: "/Users/sample/Movies/интервью.mov"),
            duration: 120.5,
            language: "ru",
            text: "привет мир",
            segments: makeSegments()
        )

        try store.append(record)
        let records = try store.readAll()

        #expect(records == [record])
    }

    @Test("запись переживает перезапуск: новый экземпляр на том же файле читает то же самое")
    func recordSurvivesRestart() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        let root = environment.root
        defer { try? FileManager.default.removeItem(at: root) }
        let record = FileTranscriptRecord(
            date: Date(timeIntervalSince1970: 1_700_000_100),
            source: .link(url: "https://www.youtube.com/watch?v=abc123"),
            duration: 300,
            language: "en",
            text: "текст переживший перезапуск"
        )
        try store.append(record)

        // Имитация перезапуска приложения — новый экземпляр хранилища на том же пути.
        let restarted = FileTranscriptStore(fileURL: store.fileURL)
        let records = try restarted.readAll()

        #expect(records == [record])
    }

    @Test("несколько append сохраняют порядок и все записи")
    func multipleAppendsPreserveOrder() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        let root = environment.root
        defer { try? FileManager.default.removeItem(at: root) }
        let first = FileTranscriptRecord(
            date: Date(timeIntervalSince1970: 1), source: .file(path: "/a.mp3"), duration: 1, text: "первая"
        )
        let second = FileTranscriptRecord(
            date: Date(timeIntervalSince1970: 2), source: .file(path: "/b.mp3"), duration: 2, text: "вторая"
        )
        let third = FileTranscriptRecord(
            date: Date(timeIntervalSince1970: 3), source: .file(path: "/c.mp3"), duration: 3, text: "третья"
        )

        try store.append(first)
        try store.append(second)
        try store.append(third)
        let records = try store.readAll()

        #expect(records == [first, second, third])
    }

    @Test("битая строка в середине файла пропускается, остальные записи читаются")
    func corruptedLineInMiddleIsSkipped() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        let root = environment.root
        defer { try? FileManager.default.removeItem(at: root) }
        let first = FileTranscriptRecord(
            date: Date(timeIntervalSince1970: 1), source: .file(path: "/a.mp3"), duration: 1, text: "до порчи"
        )
        let third = FileTranscriptRecord(
            date: Date(timeIntervalSince1970: 3), source: .file(path: "/c.mp3"), duration: 3, text: "после порчи"
        )
        try store.append(first)

        // Намеренно портим файл: дописываем недописанную/битую JSON-строку в середину,
        // имитируя аварийное завершение процесса посреди записи.
        let handle = try FileHandle(forWritingTo: store.fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"id\":\"not-valid-json\n".utf8))
        try handle.close()

        try store.append(third)
        let records = try store.readAll()

        #expect(records == [first, third])
    }

    @Test("файл, целиком не декодируемый как UTF-8, — это ошибка, а не пустой список")
    func corruptedWholeFileThrows() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        let root = environment.root
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: store.fileURL)

        #expect(throws: FileTranscriptStoreError.corruptedFile) {
            try store.readAll()
        }
    }

    @Test("readAll на несуществующем файле возвращает пустой список, а не падает")
    func readAllOnMissingFileReturnsEmpty() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        let root = environment.root
        defer { try? FileManager.default.removeItem(at: root) }

        let records = try store.readAll()

        #expect(records.isEmpty)
    }

    @Test("запись хранит источник-файл, путь, длительность, язык и сегменты с таймкодами")
    func recordStoresFileSourceFields() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        let root = environment.root
        defer { try? FileManager.default.removeItem(at: root) }
        let segments = makeSegments()
        let record = FileTranscriptRecord(
            source: .file(path: "/Users/sample/Desktop/запись.m4a"),
            duration: 42.25,
            language: "ru",
            text: "раз два три",
            segments: segments
        )

        try store.append(record)
        let read = try #require(try store.readAll().first)

        #expect(read.source == .file(path: "/Users/sample/Desktop/запись.m4a"))
        #expect(read.duration == 42.25)
        #expect(read.language == "ru")
        #expect(read.segments == segments)
    }

    @Test("запись хранит источник-ссылку и URL")
    func recordStoresLinkSourceFields() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        let root = environment.root
        defer { try? FileManager.default.removeItem(at: root) }
        let record = FileTranscriptRecord(
            source: .link(url: "https://youtu.be/dQw4w9WgXcQ"),
            duration: 212,
            text: "текст по ссылке"
        )

        try store.append(record)
        let read = try #require(try store.readAll().first)

        #expect(read.source == .link(url: "https://youtu.be/dQw4w9WgXcQ"))
        #expect(read.language == nil)
    }

    @Test("сегменты с таймкодами переживают запись и чтение")
    func segmentsRoundTripWithTimestamps() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        let root = environment.root
        defer { try? FileManager.default.removeItem(at: root) }
        let segments = [
            FileTranscriptSegment(text: "первый", startTime: 0, endTime: 1.2),
            FileTranscriptSegment(text: "второй", startTime: 1.2, endTime: 3.75)
        ]
        let record = FileTranscriptRecord(
            source: .file(path: "/x.wav"), duration: 4, text: "первый второй", segments: segments
        )

        try store.append(record)
        let read = try #require(try store.readAll().first)

        #expect(read.segments == segments)
    }

    @Test("пакетная запись 20 расшифровок не трогает history.jsonl")
    func batchAppendDoesNotTouchHistoryFile() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        let historyFileURL = environment.historyFileURL
        let root = environment.root
        defer { try? FileManager.default.removeItem(at: root) }
        let history = TranscriptHistory(fileURL: historyFileURL)
        try history.append(TranscriptRecord(date: Date(timeIntervalSince1970: 1), text: "запись из History"))
        let historyContentBefore = try Data(contentsOf: historyFileURL)

        for index in 0..<20 {
            let record = FileTranscriptRecord(
                source: .file(path: "/batch/file\(index).mp3"),
                duration: 60,
                language: "ru",
                text: "расшифровка номер \(index)",
                segments: makeSegments()
            )
            try store.append(record)
        }

        let historyContentAfter = try Data(contentsOf: historyFileURL)
        #expect(historyContentAfter == historyContentBefore)
        #expect(try history.readAll().count == 1)
        #expect(try store.readAll().count == 20)
    }

    @Test("пакетная запись 20 расшифровок укладывается в разумное время")
    func batchAppendIsFast() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        let root = environment.root
        defer { try? FileManager.default.removeItem(at: root) }

        let start = Date()
        for index in 0..<20 {
            let record = FileTranscriptRecord(
                source: .file(path: "/batch/file\(index).mp3"),
                duration: 60,
                language: "ru",
                text: "расшифровка номер \(index)",
                segments: makeSegments()
            )
            try store.append(record)
        }
        let elapsed = Date().timeIntervalSince(start)

        #expect(elapsed < 2.0)
    }
}
