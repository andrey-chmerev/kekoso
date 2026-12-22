//
//  SubtitleLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты сборки слов в реплики субтитров (`SubtitleLogic`, R16): длина строки, число строк,
/// длительность и скорость чтения — все ограничения читаемости из Netflix Timed Text Style
/// Guide (см. research.md ## Sources «Субтитры»), плюс явный сигнал, когда дословный текст
/// физически не укладывается в лимит (Pitfall 21).
@Suite("Сборка реплик субтитров (SubtitleLogic)")
struct SubtitleLogicTests {
    // MARK: - Пустой вход

    @Test("пустой вход даёт пустой результат")
    func emptyInputGivesEmptyResult() {
        #expect(SubtitleLogic.cues(from: []).isEmpty)
    }

    // MARK: - Одно слово

    @Test("одно слово даёт одну реплику без нарушений, растянутую до минимальной длительности")
    func singleWordGivesOneCueWithoutViolations() {
        let word = WordTimingLogic.Word(text: "Hello", startTime: 0, endTime: 0.3)

        let cues = SubtitleLogic.cues(from: [word])

        #expect(cues.count == 1)
        #expect(cues[0].lines == ["Hello"])
        #expect(cues[0].start == 0)
        // 0.3 с короче минимума 0,833 с — реплика держится на экране дольше слова.
        #expect(cues[0].end == 0.833)
        #expect(cues[0].violations.isEmpty)
    }

    // MARK: - Очень длинное слово

    @Test("слово длиннее лимита строки не режется — реплика получает violation .lineTooLong")
    func wordLongerThanLineLimitIsNotTruncated() {
        // "Sanaassa" — 8 символов, лимит строки сознательно занижен до 5, чтобы не городить
        // искусственно длинные слова: смысл теста — поведение на границе, а не конкретная длина.
        let word = WordTimingLogic.Word(text: "Sanaassa", startTime: 0, endTime: 1)

        let cues = SubtitleLogic.cues(from: [word], maxLineLength: 5)

        #expect(cues.count == 1)
        // Дословность важнее косметики (Pitfall 21, распространённый на длину строки):
        // слово не обрезается и не переносится по буквам — разрывы только по границам слов.
        #expect(cues[0].lines == ["Sanaassa"])
        #expect(cues[0].violations.contains(.lineTooLong))
    }

    // MARK: - Очень быстрая речь

    @Test("речь быстрее лимита CPS разбивается на более короткие реплики без нарушений")
    func fastSpeechIsSplitIntoShorterCuesWithoutViolation() {
        // 4 слова по 5 символов за 0,1 с каждое: все вместе — 23 символа за 0,4 с = 57,5 CPS,
        // сильно выше лимита 17 CPS. Половинное разбиение по границе слова уже укладывается:
        // 2 слова по 5 символов (с пробелом — 11) за 0,2 с = 55 CPS... проверим фактическим кодом,
        // здесь важно, что итоговые реплики не содержат violation и их больше одной.
        let words = [
            WordTimingLogic.Word(text: "aaaaa", startTime: 0.0, endTime: 0.1),
            WordTimingLogic.Word(text: "bbbbb", startTime: 0.1, endTime: 0.2),
            WordTimingLogic.Word(text: "ccccc", startTime: 0.2, endTime: 0.3),
            WordTimingLogic.Word(text: "ddddd", startTime: 0.3, endTime: 0.4)
        ]

        let cues = SubtitleLogic.cues(from: words, maxCPS: 17)

        #expect(cues.count > 1)
        for cue in cues {
            #expect(!cue.violations.contains(.readingTooFast))
        }
        // Разрывы — только по границам слов, ни одно слово не потеряно и не изменено.
        #expect(cues.flatMap { $0.lines.joined(separator: " ").split(separator: " ") }.map(String.init) ==
                 words.map(\.text))
    }

    @Test("если даже одно слово превышает лимит CPS, разбивать больше некуда — violation .readingTooFast")
    func singleWordFasterThanCPSLimitGetsViolation() {
        // 20 символов за 0,1 с = 200 CPS — дальше слово не разбить (разрывы только по границам слов),
        // текст не обрезается, факт превышения обязан остаться в модели.
        let word = WordTimingLogic.Word(text: "twentycharacterword!", startTime: 0, endTime: 0.1)

        let cues = SubtitleLogic.cues(from: [word], maxCPS: 17)

        #expect(cues.count == 1)
        #expect(cues[0].lines == ["twentycharacterword!"])
        #expect(cues[0].violations.contains(.readingTooFast))
    }

    // MARK: - Пауза в середине

    @Test("длинная пауза между словами не растягивает реплику дольше максимума — разрыв по границе слов")
    func longPauseBetweenWordsForcesCueBreak() {
        let before = WordTimingLogic.Word(text: "Before", startTime: 0, endTime: 0.5)
        // Пауза 7 с между словами: удержание обоих слов в одной реплике дало бы 8,5 с — больше
        // максимума 7 с, поэтому пауза обязана развести слова по разным репликам. Длительность
        // "After" сознательно взята выше 0,833 с, чтобы не смешивать эффект паузы с полом minDuration.
        let after = WordTimingLogic.Word(text: "After", startTime: 7.5, endTime: 8.5)

        let cues = SubtitleLogic.cues(from: [before, after])

        #expect(cues.count == 2)
        #expect(cues[0].lines == ["Before"])
        #expect(cues[0].start == 0)
        #expect(cues[0].end == 0.833)
        #expect(cues[1].lines == ["After"])
        #expect(cues[1].start == 7.5)
        #expect(cues[1].end == 8.5)
    }
}
