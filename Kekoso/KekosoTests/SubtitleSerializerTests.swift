//
//  SubtitleSerializerTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты сериализации реплик (`SubtitleLogic.Cue`) в TXT, SRT и VTT (R15, AC14–AC16).
///
/// Форматы собираются из уже готовых реплик, а не заново из текста — `TextPostProcessor` к
/// результату не применяется, потому что он схлопывает переводы строк, которые в SRT/VTT
/// значимы (research.md Pitfall 22).
@Suite("Сериализация субтитров (SubtitleSerializer)")
struct SubtitleSerializerTests {
    private func cue(
        _ lines: [String], start: TimeInterval = 0, end: TimeInterval = 1
    ) -> SubtitleLogic.Cue {
        SubtitleLogic.Cue(lines: lines, start: start, end: end, violations: [])
    }

    // MARK: - Пустой вход

    @Test("пустой список реплик даёт пустой TXT и SRT, а VTT — только заголовок")
    func emptyCuesGiveEmptyOutputs() {
        #expect(SubtitleSerializer.txt(from: []).isEmpty)
        #expect(SubtitleSerializer.srt(from: []).isEmpty)
        #expect(SubtitleSerializer.vtt(from: []) == "WEBVTT\n\n")
    }

    // MARK: - TXT

    @Test("TXT склеивает строки реплики пробелом, а реплики между собой — переводом строки")
    func txtJoinsLinesAndCues() {
        let cues = [cue(["Привет", "мир"]), cue(["Вторая реплика"])]

        let result = SubtitleSerializer.txt(from: cues)

        #expect(result == "Привет мир\nВторая реплика")
    }

    // MARK: - SRT

    @Test("SRT нумерует блоки с 1, форматирует таймкод HH:MM:SS,mmm и разделяет блоки пустой строкой")
    func srtFormatsBlocksAndTimecodes() {
        let cues = [
            cue(["Первая"], start: 0, end: 1.5),
            cue(["Вторая"], start: 2, end: 3.25)
        ]

        let result = SubtitleSerializer.srt(from: cues)

        let expected = """
        1
        00:00:00,000 --> 00:00:01,500
        Первая

        2
        00:00:02,000 --> 00:00:03,250
        Вторая
        """
        #expect(result == expected)
    }

    @Test("SRT: часы всегда двузначные при длительности больше часа")
    func srtHoursAreAlwaysTwoDigits() {
        let cues = [cue(["Реплика"], start: 3661.2, end: 3665.0)]

        let result = SubtitleSerializer.srt(from: cues)

        #expect(result.contains("01:01:01,200 --> 01:01:05,000"))
    }

    @Test("SRT: перевод строки внутри реплики сохраняется как несколько строк текста")
    func srtKeepsMultilineCueText() {
        let cues = [cue(["Первая строка", "Вторая строка"], start: 0, end: 1)]

        let result = SubtitleSerializer.srt(from: cues)

        #expect(result == "1\n00:00:00,000 --> 00:00:01,000\nПервая строка\nВторая строка")
    }

    @Test("SRT: последовательность --> внутри текста реплики обезврежена и не ломает блок")
    func srtNeutralizesArrowSequence() {
        let cues = [cue(["Он сказал --> и ушёл"], start: 0, end: 1)]

        let result = SubtitleSerializer.srt(from: cues)

        #expect(!result.contains("Он сказал --> и ушёл"))
        // Блок остаётся ровно из трёх строк (номер, таймкод, текст) — вставленный "-->"
        // не породил лишнюю псевдо-таймкодную строку.
        #expect(result.split(separator: "\n", omittingEmptySubsequences: false).count == 3)
    }

    // MARK: - VTT

    @Test("VTT начинается с WEBVTT и двух переводов строки, таймкод через точку, часы указаны")
    func vttStartsWithHeaderAndUsesDotTimecode() {
        let cues = [cue(["Реплика"], start: 0, end: 1.5)]

        let result = SubtitleSerializer.vtt(from: cues)

        #expect(result == "WEBVTT\n\n00:00:00.000 --> 00:00:01.500\nРеплика")
    }

    @Test("VTT: последовательность --> внутри текста реплики обезврежена")
    func vttNeutralizesArrowSequence() {
        let cues = [cue(["Он сказал --> и ушёл"], start: 0, end: 1)]

        let result = SubtitleSerializer.vtt(from: cues)

        #expect(!result.contains("Он сказал --> и ушёл"))
    }

    @Test("VTT: амперсанд экранируется как &amp;")
    func vttEscapesAmpersand() {
        let cues = [cue(["Соль & перец"], start: 0, end: 1)]

        let result = SubtitleSerializer.vtt(from: cues)

        #expect(result.contains("Соль &amp; перец"))
        #expect(!result.contains("Соль & перец"))
    }

    @Test("VTT: угловая скобка < экранируется как &lt;")
    func vttEscapesLessThan() {
        let cues = [cue(["a < b"], start: 0, end: 1)]

        let result = SubtitleSerializer.vtt(from: cues)

        #expect(result.contains("a &lt; b"))
        #expect(!result.contains("a < b"))
    }

    @Test("VTT: перевод строки внутри реплики сохраняется как несколько строк текста")
    func vttKeepsMultilineCueText() {
        let cues = [cue(["Первая строка", "Вторая строка"], start: 0, end: 1)]

        let result = SubtitleSerializer.vtt(from: cues)

        #expect(result == "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nПервая строка\nВторая строка")
    }
}
