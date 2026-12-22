//
//  TranscriptExportLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты выгрузки расшифровки из раздела `Transcribe` (`TranscriptExportLogic`): текст в
/// выбранном формате и имя файла по умолчанию (R15).
@Suite("Выгрузка расшифровки (TranscriptExportLogic)")
struct TranscriptExportLogicTests {
    /// Запись из двух слов: "Hello" (0–0.5с) и "world" (0.5–1с) — тот же приём склейки токенов
    /// в слово через ведущий пробел, что и `WordTimingLogic` (второй сегмент начинается с " ").
    private func record(
        text: String = "Hello world",
        segments: [FileTranscriptSegment] = [
            FileTranscriptSegment(text: "Hello", startTime: 0, endTime: 0.5),
            FileTranscriptSegment(text: " world", startTime: 0.5, endTime: 1)
        ]
    ) -> FileTranscriptRecord {
        FileTranscriptRecord(source: .file(path: "/tmp/podcast.mp3"), duration: 1, text: text, segments: segments)
    }

    // MARK: - Имя файла по умолчанию

    @Test("имя файла по умолчанию для источника-файла — исходное имя с новым расширением", arguments: [
        (TranscriptExportLogic.Format.txt, "podcast.txt"),
        (TranscriptExportLogic.Format.srt, "podcast.srt"),
        (TranscriptExportLogic.Format.vtt, "podcast.vtt")
    ])
    func defaultFileNameForFileSourceUsesOriginalNameWithNewExtension(
        format: TranscriptExportLogic.Format, expected: String
    ) {
        let url = URL(fileURLWithPath: "/tmp/podcast.mp3")

        #expect(TranscriptExportLogic.defaultFileName(for: .file(url), format: format) == expected)
    }

    @Test("источник-файл с составным именем теряет только последнее расширение")
    func defaultFileNameForFileSourceKeepsRestOfCompoundName() {
        let url = URL(fileURLWithPath: "/tmp/podcast.final.mov")

        let name = TranscriptExportLogic.defaultFileName(for: .file(url), format: .srt)

        #expect(name == "podcast.final.srt")
    }

    @Test("источник-ссылка не несёт исходного имени файла — используется имя Transcript", arguments: [
        (TranscriptExportLogic.Format.txt, "Transcript.txt"),
        (TranscriptExportLogic.Format.srt, "Transcript.srt"),
        (TranscriptExportLogic.Format.vtt, "Transcript.vtt")
    ])
    func defaultFileNameForLinkSourceFallsBackToGenericName(
        format: TranscriptExportLogic.Format, expected: String
    ) {
        let url = URL(string: "https://youtube.com/watch?v=abc123")!

        #expect(TranscriptExportLogic.defaultFileName(for: .link(url), format: format) == expected)
    }

    // MARK: - Текст выгрузки

    @Test("TXT склеивает слова записи в текст без таймкодов")
    func txtJoinsWordsOfRecord() {
        let result = TranscriptExportLogic.text(for: record(), format: .txt)

        #expect(result == "Hello world")
    }

    @Test("SRT собирает блок с таймкодом из сегментов записи (AC14)")
    func srtBuildsTimedBlockFromRecordSegments() {
        let result = TranscriptExportLogic.text(for: record(), format: .srt)

        #expect(result.contains("00:00:00,000 --> 00:00:01,000"))
        #expect(result.contains("Hello world"))
    }

    @Test("VTT начинается с WEBVTT и несёт таймкод через точку (AC15)")
    func vttBuildsHeaderAndTimedBlockFromRecordSegments() {
        let result = TranscriptExportLogic.text(for: record(), format: .vtt)

        #expect(result.hasPrefix("WEBVTT\n\n"))
        #expect(result.contains("00:00:00.000 --> 00:00:01.000"))
        #expect(result.contains("Hello world"))
    }

    @Test("TXT без сегментов не даёт пустой файл — выгружается сырой текст записи")
    func txtFallsBackToRawTextWhenNoSegments() {
        let result = TranscriptExportLogic.text(
            for: record(text: "Расшифровка без таймкодов", segments: []), format: .txt
        )

        #expect(result == "Расшифровка без таймкодов")
    }

    @Test("SRT без сегментов честно пуст — тайминги не выдумываются")
    func srtIsEmptyWhenNoSegments() {
        let result = TranscriptExportLogic.text(for: record(segments: []), format: .srt)

        #expect(result.isEmpty)
    }

    @Test("VTT без сегментов несёт только заголовок — тайминги не выдумываются")
    func vttIsHeaderOnlyWhenNoSegments() {
        let result = TranscriptExportLogic.text(for: record(segments: []), format: .vtt)

        #expect(result == "WEBVTT\n\n")
    }

    // MARK: - Формат

    @Test("расширение формата совпадает с сырым значением enum")
    func formatFileExtensionMatchesRawValue() {
        for format in TranscriptExportLogic.Format.allCases {
            #expect(format.fileExtension == format.rawValue)
        }
    }

    @Test("название формата в меню называет расширение файла")
    func formatMenuTitleMentionsExtension() {
        for format in TranscriptExportLogic.Format.allCases {
            #expect(format.menuTitle.contains(".\(format.rawValue)"))
        }
    }

    // MARK: - Поиск записи по источнику задачи

    @Test("находит запись хранилища по совпадающему источнику задачи")
    func recordFindsMatchingStoredSource() {
        let matching = record()
        let other = FileTranscriptRecord(source: .file(path: "/tmp/other.mp3"), duration: 2, text: "Другое")

        let found = TranscriptExportLogic.record(
            for: .file(URL(fileURLWithPath: "/tmp/podcast.mp3")), in: [other, matching]
        )

        #expect(found == matching)
    }

    @Test("не находит запись, если источник задачи ещё не расшифрован")
    func recordReturnsNilWhenSourceIsMissing() {
        let found = TranscriptExportLogic.record(
            for: .file(URL(fileURLWithPath: "/tmp/unknown.mp3")), in: [record()]
        )

        #expect(found == nil)
    }

    @Test("при нескольких записях одного источника находится последняя по порядку")
    func recordPicksLastMatchWhenSourceRepeats() {
        let first = record(text: "Первая расшифровка")
        let second = record(text: "Вторая расшифровка")

        let found = TranscriptExportLogic.record(
            for: .file(URL(fileURLWithPath: "/tmp/podcast.mp3")), in: [first, second]
        )

        #expect(found?.text == "Вторая расшифровка")
    }
}
