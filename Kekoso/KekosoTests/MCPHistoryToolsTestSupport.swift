//
//  MCPHistoryToolsTestSupport.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

// Фейки трёх хранилищ истории для `MCPHistoryToolsTests.swift`, вынесенные отдельным файлом по
// образцу `MCPLibraryToolsTestSupport.swift`: сьют остаётся списком проверок, а не наполовину
// стендом, и не перешагивает порог `file_length` swiftlint.

/// Чтение истории диктовки в памяти. Считает обращения: тест гейта доказывает не только то, что
/// отказ пришёл, но и то, что при выключенном тумблере файл истории не открывался вовсе.
final class FakeTranscriptHistoryReader: TranscriptHistoryReading, @unchecked Sendable {
    var records: [TranscriptRecord] = []
    var errorToThrow: Error?
    private(set) var readCount = 0

    func readAll() throws -> [TranscriptRecord] {
        readCount += 1
        if let errorToThrow { throw errorToThrow }
        return records
    }
}

/// Хранилище расшифровок файлов и ссылок в памяти.
final class FakeFileTranscriptStore: FileTranscriptStoring, @unchecked Sendable {
    var records: [FileTranscriptRecord] = []
    var errorToThrow: Error?
    private(set) var readCount = 0

    var fileURL: URL { URL(fileURLWithPath: "/tmp/kekoso-tests/file-transcripts.jsonl") }

    func append(_ record: FileTranscriptRecord) throws { records.append(record) }

    func readAll() throws -> [FileTranscriptRecord] {
        readCount += 1
        if let errorToThrow { throw errorToThrow }
        return records
    }
}

/// Хранилище записей созвонов в памяти. Пути дорожек возвращаются формально — чтение истории
/// их не трогает вовсе, а `RecordingStoring` требует их для конвейера записи.
final class FakeRecordingStore: RecordingStoring, @unchecked Sendable {
    var recordings: [CallRecording] = []
    var errorToThrow: Error?
    private(set) var readCount = 0

    private let root = URL(fileURLWithPath: "/tmp/kekoso-tests/recordings")

    func prepareFolder(for id: UUID) throws -> URL { root.appendingPathComponent(id.uuidString) }

    func trackURL(for id: UUID, track: RecordingTrack) -> URL {
        root.appendingPathComponent(id.uuidString).appendingPathComponent("\(track.rawValue).m4a")
    }

    func cleanedTrackURL(for id: UUID, track: RecordingTrack) -> URL {
        root.appendingPathComponent(id.uuidString).appendingPathComponent("\(track.rawValue)-clean.m4a")
    }

    func save(_ recording: CallRecording) throws {
        recordings.removeAll { $0.id == recording.id }
        recordings.append(recording)
    }

    func readAll() throws -> [CallRecording] {
        readCount += 1
        if let errorToThrow { throw errorToThrow }
        return recordings
    }

    func delete(id: UUID) throws { recordings.removeAll { $0.id == id } }
}

/// Ошибка чтения для тестов «диск сломался» — своя, чтобы не притворяться настоящей ошибкой
/// хранилища, форму которой обработчик не разбирает.
struct FakeStorageReadError: Error {}
