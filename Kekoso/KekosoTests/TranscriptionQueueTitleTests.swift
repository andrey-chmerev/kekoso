//
//  TranscriptionQueueTitleTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты хранения названия видео (`TranscriptionQueueStore`). Название приходит из сети, но
/// живёт на диске вместе с задачей — иначе после перезапуска строка снова подписывалась бы
/// длинной ссылкой, хотя название уже было получено.
@Suite("Название видео в хранилище очереди")
struct TranscriptionQueueTitleTests {
    private func makeScratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("QueueTitleTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test("название переживает перезапуск вместе с задачей")
    func titleSurvivesRestart() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("queue.json")
        let link = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ"))

        let job = TranscriptionJob(source: .link(link), state: .done, title: "Разбор Liquid Glass")
        TranscriptionQueueStore(fileURL: fileURL).save([job])

        let loaded = TranscriptionQueueStore(fileURL: fileURL).load()

        #expect(loaded.count == 1)
        #expect(loaded.first?.title == "Разбор Liquid Glass")
        #expect(TranscribeViewLogic.displayName(for: try #require(loaded.first)) == "Разбор Liquid Glass")
    }

    @Test("файл очереди, записанный до появления поля, читается как задача без названия")
    func queueWrittenBeforeTitleFieldStillLoads() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("queue.json")

        // Ровно тот JSON, который писала прошлая версия: поля `title` в нём нет вовсе.
        // Разбор обязан пережить это молча — иначе обновление приложения теряло бы всю очередь.
        let legacy = """
        [{"id":"\(UUID().uuidString)","source":{"link":{"url":"https://youtu.be/dQw4w9WgXcQ"}},\
        "state":{"done":{}}}]
        """
        try Data(legacy.utf8).write(to: fileURL)

        let loaded = TranscriptionQueueStore(fileURL: fileURL).load()

        #expect(loaded.count == 1)
        #expect(loaded.first?.title == nil)
    }
}
