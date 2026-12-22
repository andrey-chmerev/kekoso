//
//  RecordingExportLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты выгрузки стенограммы созвона.
///
/// Главное, что здесь закрепляется: **метка стороны доезжает до файла**. Стенограмма созвона без
/// «You»/«Others» — сплошной монолог, в котором не разобрать, кто что сказал, то есть ровно то,
/// ради чего писались две дорожки, теряется на последнем шаге.
@Suite("Выгрузка стенограммы созвона (RecordingExportLogic)")
struct RecordingExportLogicTests {
    private func recording(
        startedAt: Date = Date(timeIntervalSince1970: 1_756_400_000),
        lines: [CallTranscriptLine] = []
    ) -> CallRecording {
        CallRecording(startedAt: startedAt, duration: 90, state: .ready, lines: lines, language: "en")
    }

    private var sampleLines: [CallTranscriptLine] {
        [
            CallTranscriptLine(track: .system, text: "Can you hear me?", startTime: 1, endTime: 2.5),
            CallTranscriptLine(track: .microphone, text: "Yes, loud and clear.", startTime: 3, endTime: 4.2)
        ]
    }

    @Test("Копируемый текст называет сторону у каждой реплики")
    func plainTextNamesSpeakers() {
        let text = RecordingExportLogic.plainText(for: recording(lines: sampleLines))

        #expect(text == "Others: Can you hear me?\nYou: Yes, loud and clear.")
    }

    @Test("SRT несёт и метки сторон, и таймкоды")
    func srtCarriesSpeakersAndTimecodes() {
        let srt = RecordingExportLogic.text(for: recording(lines: sampleLines), format: .srt)

        #expect(srt.contains("Others: Can you hear me?"))
        #expect(srt.contains("You: Yes, loud and clear."))
        #expect(srt.contains("00:00:01,000 --> 00:00:02,500"))
        #expect(srt.hasPrefix("1\n"))
    }

    @Test("VTT начинается обязательной сигнатурой формата")
    func vttHasSignature() {
        let vtt = RecordingExportLogic.text(for: recording(lines: sampleLines), format: .vtt)

        #expect(vtt.hasPrefix("WEBVTT\n\n"))
        #expect(vtt.contains("00:00:03.000 --> 00:00:04.200"))
    }

    @Test("Каждая реплика — своя субтитровая реплика: стороны не склеиваются в одну")
    func speakersNeverShareACue() {
        let cues = RecordingExportLogic.cues(from: recording(lines: sampleLines))

        #expect(cues.count == 2)
        #expect(cues[0].lines == ["Others: Can you hear me?"])
        #expect(cues[1].lines == ["You: Yes, loud and clear."])
    }

    @Test("Имя файла человек найдёт через месяц — это дата созвона, а не идентификатор папки")
    func fileNameIsHumanReadable() {
        let name = RecordingExportLogic.defaultFileName(
            for: recording(startedAt: Date(timeIntervalSince1970: 1_756_400_000)),
            format: .srt
        )

        #expect(name.hasPrefix("Call recording "))
        #expect(name.hasSuffix(".srt"))
        // Двоеточие Finder показывает как «/» — в имени файла его быть не должно.
        #expect(!name.contains(":"))
    }

    @Test("Пустая лента не предлагается к выгрузке — файл вышел бы пустым")
    func emptyRecordingHasNothingToExport() {
        #expect(!RecordingExportLogic.hasContent(recording(lines: [])))
        #expect(RecordingExportLogic.hasContent(recording(lines: sampleLines)))
    }

    @Test("Пустая лента даёт пустой текст, а не строку-заглушку")
    func emptyRecordingProducesEmptyText() {
        #expect(RecordingExportLogic.plainText(for: recording(lines: [])).isEmpty)
        #expect(RecordingExportLogic.text(for: recording(lines: []), format: .srt).isEmpty)
    }
}
