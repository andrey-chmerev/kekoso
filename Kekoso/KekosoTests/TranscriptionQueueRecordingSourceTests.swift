//
//  TranscriptionQueueRecordingSourceTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты записи созвона как источника задачи очереди.
///
/// Новый кейс `JobSource` разбирается в шести местах проекта, и компилятор укажет не на все:
/// часть переключений имеет `default`-ветку или сравнивает значения. Здесь проверяются именно
/// те следствия, которые человек увидел бы сломанными: имя строки в очереди, восстановление
/// задачи после перезапуска и имя выгружаемого файла.
@Suite("Запись созвона как источник задачи очереди")
struct TranscriptionQueueRecordingSourceTests {
    private let recordingID = UUID(uuidString: "6C3E1B62-6C0E-4B2A-9E1C-5A9D0C4E7F11") ?? UUID()
    private var trackURL: URL {
        URL(fileURLWithPath: "/tmp/Recordings/\(recordingID.uuidString)/system.m4a")
    }

    @Test("Строка очереди называет сторону разговора, а не путь во внутреннюю папку")
    func queueRowNamesTheSpeaker() {
        let source = JobSource.recording(id: recordingID, track: .system, url: trackURL)
        let name = TranscribeViewLogic.displayName(for: source)

        #expect(name == "Call recording — Others")
        #expect(!name.contains("/"))
        #expect(!name.contains(".m4a"))
    }

    @Test("Микрофонная дорожка называется стороной «You»")
    func microphoneTrackIsYou() {
        let source = JobSource.recording(id: recordingID, track: .microphone, url: trackURL)
        #expect(TranscribeViewLogic.displayName(for: source) == "Call recording — You")
    }

    @Test("У записи нет копируемой ссылки — копировать там нечего")
    func recordingHasNoCopyableLink() {
        let source = JobSource.recording(id: recordingID, track: .system, url: trackURL)
        #expect(TranscribeViewLogic.copyableLink(for: source) == nil)
    }

    @Test("Запись отличается символом от файла и ссылки — это другой род задачи")
    func recordingHasItsOwnSymbol() {
        let recording = JobSource.recording(id: recordingID, track: .system, url: trackURL)
        let file = JobSource.file(URL(fileURLWithPath: "/tmp/audio.m4a"))
        let link = JobSource.link(URL(fileURLWithPath: "/tmp"))

        let symbol = TranscribeViewLogic.sourceSymbol(for: recording)
        #expect(symbol != TranscribeViewLogic.sourceSymbol(for: file))
        #expect(symbol != TranscribeViewLogic.sourceSymbol(for: link))
    }

    @Test("Задача-запись переживает перезапуск приложения")
    func recordingSourceSurvivesRestart() throws {
        let source = JobSource.recording(id: recordingID, track: .microphone, url: trackURL)
        let persisted = PersistedJobSource(source)

        let data = try JSONEncoder().encode(persisted)
        let restored = try JSONDecoder().decode(PersistedJobSource.self, from: data)

        #expect(restored.makeSource() == source)
    }

    @Test("Битая дорожка в сохранённой очереди не восстанавливается, но и не роняет чтение")
    func brokenPersistedRecordingIsSkipped() {
        let broken = PersistedJobSource.recording(id: "not-a-uuid", track: "system", path: "/tmp/x.m4a")
        #expect(broken.makeSource() == nil)

        let unknownTrack = PersistedJobSource.recording(
            id: recordingID.uuidString,
            track: "loudspeaker-from-the-future",
            path: "/tmp/x.m4a"
        )
        #expect(unknownTrack.makeSource() == nil)
    }

    @Test("Выгруженный файл называется по стороне разговора, а не system.m4a")
    func exportFileNameIsHumanReadable() {
        let source = JobSource.recording(id: recordingID, track: .system, url: trackURL)
        let name = TranscriptExportLogic.defaultFileName(for: source, format: .srt)

        #expect(name == "Call recording — Others.srt")
    }

    @Test("Две дорожки одной записи — разные задачи, а не дубль друг друга")
    func twoTracksAreNotDuplicates() {
        let system = JobSource.recording(id: recordingID, track: .system, url: trackURL)
        let microphone = JobSource.recording(
            id: recordingID,
            track: .microphone,
            url: trackURL.deletingLastPathComponent().appendingPathComponent("microphone.m4a")
        )

        #expect(system != microphone)
        #expect(!TranscriptionQueueLogic.isDuplicate(microphone, among: [
            TranscriptionJob(source: system, language: nil, state: .waiting)
        ]))
    }

    @Test("Файл дорожки доступен через общий доступ к источнику, у ссылки файла ещё нет")
    func fileURLIsExposed() {
        let source = JobSource.recording(id: recordingID, track: .system, url: trackURL)
        #expect(source.fileURL == trackURL)

        let file = URL(fileURLWithPath: "/tmp/audio.m4a")
        #expect(JobSource.file(file).fileURL == file)
        // У ссылки файла нет по определению: его ещё предстоит скачать, и вернуть здесь что-то
        // непустое значило бы соврать вызывающему коду про готовый к чтению файл.
        #expect(JobSource.link(URL(fileURLWithPath: "/tmp")).fileURL == nil)
    }
}
