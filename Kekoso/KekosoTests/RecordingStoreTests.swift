//
//  RecordingStoreTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты хранилища записей созвонов на временном каталоге.
///
/// Проверяется не только «сохранили — прочитали», но и то, ради чего запись хранится папкой:
/// удаление уносит аудио вместе с описанием, битое описание одной записи не прячет остальные,
/// а чистка по сроку хранения не трогает запись, которая прямо сейчас в работе.
@Suite("Хранилище записей созвонов (RecordingStore)")
struct RecordingStoreTests {
    private func makeStore() throws -> (store: RecordingStore, root: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kekoso-recordings-\(UUID().uuidString)", isDirectory: true)
        return (RecordingStore(rootURL: root), root)
    }

    private func recording(
        id: UUID = UUID(),
        startedAt: Date = Date(timeIntervalSince1970: 1_756_400_000),
        state: CallRecordingState = .ready
    ) -> CallRecording {
        CallRecording(id: id, startedAt: startedAt, duration: 120, state: state, lines: [], language: "en")
    }

    @Test("Сохранённая запись читается обратно без потерь")
    func savedRecordingIsReadBack() throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let original = recording()
        try store.save(original)

        let restored = try store.readAll()
        #expect(restored == [original])
    }

    @Test("Записи отдаются свежими первыми — как очередь и история")
    func recordingsAreSortedNewestFirst() throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let older = recording(startedAt: Date(timeIntervalSince1970: 1_000_000))
        let newer = recording(startedAt: Date(timeIntervalSince1970: 2_000_000))
        try store.save(older)
        try store.save(newer)

        #expect(try store.readAll().map(\.startedAt) == [newer.startedAt, older.startedAt])
    }

    @Test("Пустое хранилище — это пустой список, а не ошибка")
    func missingRootIsEmptyNotAnError() throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(try store.readAll().isEmpty)
    }

    @Test("Повторное сохранение обновляет запись, а не плодит вторую")
    func savingTwiceUpdatesInPlace() throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        var record = recording(state: .recording)
        try store.save(record)
        record.state = .ready
        record.duration = 300
        try store.save(record)

        let all = try store.readAll()
        #expect(all.count == 1)
        #expect(all.first?.state == .ready)
        #expect(all.first?.duration == 300)
    }

    @Test("Удаление уносит и описание, и аудиодорожки")
    func deleteRemovesAudioToo() throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let record = recording()
        _ = try store.prepareFolder(for: record.id)
        try store.save(record)

        let micURL = store.trackURL(for: record.id, track: .microphone)
        try Data("fake audio".utf8).write(to: micURL)
        #expect(FileManager.default.fileExists(atPath: micURL.path))

        try store.delete(id: record.id)

        #expect(try store.readAll().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: micURL.path))
    }

    @Test("Удаление несуществующей записи не бросает — повторное нажатие не должно падать")
    func deletingMissingRecordingIsHarmless() throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(throws: Never.self) { try store.delete(id: UUID()) }
    }

    @Test("Битое описание одной записи не прячет остальные")
    func brokenDescriptorDoesNotHideOthers() throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let healthy = recording()
        try store.save(healthy)

        let brokenID = UUID()
        let brokenFolder = try store.prepareFolder(for: brokenID)
        try Data("{ this is not json".utf8)
            .write(to: brokenFolder.appendingPathComponent("record.json"))

        let all = try store.readAll()
        #expect(all.map(\.id) == [healthy.id])
    }

    @Test("Дорожки лежат в папке записи и различаются именами")
    func trackURLsAreInsideTheRecordingFolder() throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID()
        let mic = store.trackURL(for: id, track: .microphone)
        let system = store.trackURL(for: id, track: .system)

        #expect(mic != system)
        #expect(mic.deletingLastPathComponent() == system.deletingLastPathComponent())
        #expect(mic.deletingLastPathComponent().lastPathComponent == id.uuidString)
    }

    @Test("Чистка по сроку удаляет старые записи и возвращает их число")
    func pruningRemovesOldRecordings() throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let old = recording(startedAt: Date(timeIntervalSince1970: 1_000_000))
        let fresh = recording(startedAt: Date(timeIntervalSince1970: 3_000_000))
        try store.save(old)
        try store.save(fresh)

        let removed = try store.removeRecords(olderThan: Date(timeIntervalSince1970: 2_000_000))

        #expect(removed == 1)
        #expect(try store.readAll().map(\.id) == [fresh.id])
    }

    @Test("Чистка не трогает запись, которая прямо сейчас в работе")
    func pruningSparesRecordingsInProgress() throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let live = recording(startedAt: Date(timeIntervalSince1970: 1_000_000), state: .recording)
        let transcribing = recording(startedAt: Date(timeIntervalSince1970: 1_000_000), state: .transcribing(0.3))
        try store.save(live)
        try store.save(transcribing)

        let removed = try store.removeRecords(olderThan: Date(timeIntervalSince1970: 2_000_000))

        #expect(removed == 0)
        #expect(try store.readAll().count == 2)
    }

    @Test("Новые дорожки пишутся в ADTS, старые M4A остаются доступны")
    func legacyTrackLookup() throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let folder = try store.prepareFolder(for: id)
        #expect(store.trackURL(for: id, track: .system).lastPathComponent == "system.aac")
        let legacy = folder.appendingPathComponent("system.m4a")
        try Data([1]).write(to: legacy)
        #expect(store.trackURL(for: id, track: .system).path == legacy.path)
    }

    @Test("Аудио, оставшееся до первого сохранения описания, попадает в восстановление")
    func missingDescriptor() throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        _ = try store.prepareFolder(for: id)
        #expect(try store.readAll().isEmpty)
        let url = store.trackURL(for: id, track: .system)
        let writer = try TrackWriter(url: url, sampleRate: 24000)
        writer.enqueue(Array(repeating: 0, count: 24000))
        writer.close()
        let found = try #require(store.readAll().first)
        #expect(try store.read(id: id)?.state == .recording)
        #expect(found.id == id)
        #expect(found.state == .recording)
        #expect(found.duration == 0)
    }
}
