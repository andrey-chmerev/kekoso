//
//  WordTimingLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты склейки токенов в слова (`WordTimingLogic`) — база для сборки субтитров (R16, Task 6):
/// движок отдаёт подсловные токены с таймкодами в `Segment`, а читателю субтитров нужны слова.
@Suite("Склейка токенов в слова (WordTimingLogic)")
struct WordTimingLogicTests {
    // MARK: - Пустой вход

    @Test("пустой вход даёт пустой результат")
    func emptyInputGivesEmptyResult() {
        #expect(WordTimingLogic.words(from: []).isEmpty)
    }

    // MARK: - Одиночный токен

    @Test("одиночный токен без пробела даёт одно слово")
    func singleTokenWithoutLeadingSpaceGivesOneWord() {
        let tokens = [Segment(text: "Hello", startTime: 0, endTime: 0.4)]

        let words = WordTimingLogic.words(from: tokens)

        #expect(words == [WordTimingLogic.Word(text: "Hello", startTime: 0, endTime: 0.4)])
    }

    // MARK: - Последовательность подслов

    @Test("подслова без пробела склеиваются в одно слово с границами первого и последнего токена")
    func subwordTokensGlueIntoOneWord() {
        let tokens = [
            Segment(text: "Hel", startTime: 0, endTime: 0.1),
            Segment(text: "lo", startTime: 0.1, endTime: 0.3)
        ]

        let words = WordTimingLogic.words(from: tokens)

        #expect(words == [WordTimingLogic.Word(text: "Hello", startTime: 0, endTime: 0.3)])
    }

    @Test("токен, начинающийся с пробела, открывает новое слово")
    func leadingSpaceTokenStartsNewWord() {
        let tokens = [
            Segment(text: " Hel", startTime: 0, endTime: 0.1),
            Segment(text: "lo", startTime: 0.1, endTime: 0.3),
            Segment(text: " wor", startTime: 0.4, endTime: 0.5),
            Segment(text: "ld", startTime: 0.5, endTime: 0.7)
        ]

        let words = WordTimingLogic.words(from: tokens)

        #expect(words == [
            WordTimingLogic.Word(text: "Hello", startTime: 0, endTime: 0.3),
            WordTimingLogic.Word(text: "world", startTime: 0.4, endTime: 0.7)
        ])
    }

    @Test("ведущий пробел в слове обрезается")
    func leadingSpaceIsTrimmedFromWordText() {
        let tokens = [Segment(text: " Hello", startTime: 0, endTime: 0.4)]

        let words = WordTimingLogic.words(from: tokens)

        #expect(words == [WordTimingLogic.Word(text: "Hello", startTime: 0, endTime: 0.4)])
    }

    @Test("несколько отдельных слов подряд без склейки")
    func multipleSeparateWordsInSequence() {
        let tokens = [
            Segment(text: "One", startTime: 0, endTime: 0.2),
            Segment(text: " two", startTime: 0.2, endTime: 0.5),
            Segment(text: " three", startTime: 0.5, endTime: 0.9)
        ]

        let words = WordTimingLogic.words(from: tokens)

        #expect(words.map(\.text) == ["One", "two", "three"])
        #expect(words.map(\.startTime) == [0, 0.2, 0.5])
        #expect(words.map(\.endTime) == [0.2, 0.5, 0.9])
    }

    // MARK: - Пустые токены

    @Test("токен из одного пробела не создаёт пустое слово")
    func whitespaceOnlyTokenDoesNotCreateEmptyWord() {
        let tokens = [
            Segment(text: "One", startTime: 0, endTime: 0.2),
            Segment(text: " ", startTime: 0.2, endTime: 0.25),
            Segment(text: " two", startTime: 0.25, endTime: 0.5)
        ]

        let words = WordTimingLogic.words(from: tokens)

        #expect(words.map(\.text) == ["One", "two"])
    }
}
