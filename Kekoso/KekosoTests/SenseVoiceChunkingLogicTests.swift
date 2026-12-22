//
//  SenseVoiceChunkingLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Проверяет нарезку длинного клипа для SenseVoiceSmall и склейку окон.
///
/// Проверять есть что: CoreML-препроцессор модели принимает строго 3200…480000 сэмплов
/// (0.2…30 с при 16 кГц) и всё, что вне диапазона, отвергает целиком. До нарезки диктовка
/// длиннее получаса секунд падала с «Size (1499858) of dimension (1) is not in allowed range».
@Suite("Нарезка клипа для SenseVoice (SenseVoiceChunkingLogic)")
struct SenseVoiceChunkingLogicTests {
    private let maximum = SenseVoiceChunkingLogic.maximumWindowSamples
    private let minimum = SenseVoiceChunkingLogic.minimumWindowSamples
    private let overlap = SenseVoiceChunkingLogic.overlapSamples

    // MARK: - Границы окон

    @Test("пустой клип не даёт ни одного окна")
    func emptyClipHasNoWindows() {
        #expect(SenseVoiceChunkingLogic.windows(sampleCount: 0).isEmpty)
    }

    @Test("клип ровно в 30 секунд остаётся одним окном")
    func clipAtTheCeilingStaysWhole() {
        let windows = SenseVoiceChunkingLogic.windows(sampleCount: maximum)

        #expect(windows == [0..<maximum])
    }

    @Test("клип длиннее 30 секунд хотя бы на сэмпл режется на два окна")
    func clipJustOverTheCeilingIsSplit() {
        let windows = SenseVoiceChunkingLogic.windows(sampleCount: maximum + 1)

        #expect(windows.count == 2)
        #expect(windows.first == 0..<maximum)
        #expect(windows.last?.upperBound == maximum + 1)
    }

    @Test("ни одно окно не выходит за границы, которые принимает препроцессор")
    func everyWindowFitsThePreprocessorRange() {
        let lengths = [maximum + 1, 900_000, 1_499_858, 3_000_000, maximum * 4]

        for length in lengths {
            let windows = SenseVoiceChunkingLogic.windows(sampleCount: length)
            for window in windows {
                #expect(window.count <= maximum, "окно длиннее 30 с при клипе \(length)")
                #expect(window.count >= minimum, "окно короче 0.2 с при клипе \(length)")
                #expect(window.lowerBound >= 0 && window.upperBound <= length)
            }
        }
    }

    @Test("окна перекрываются и покрывают клип целиком, без дыр")
    func windowsOverlapAndCoverEverything() {
        let length = 1_499_858
        let windows = SenseVoiceChunkingLogic.windows(sampleCount: length)

        #expect(windows.first?.lowerBound == 0)
        #expect(windows.last?.upperBound == length)
        for (previous, next) in zip(windows, windows.dropFirst()) {
            #expect(next.lowerBound < previous.upperBound, "между окнами дыра")
            #expect(previous.upperBound - next.lowerBound >= overlap, "перекрытие меньше двух секунд")
        }
    }

    @Test("короткий хвост не даёт окна короче нижней границы — оно сдвигается назад")
    func shortTailIsGrownBackwardsInsteadOfStayingTiny() throws {
        // Клип, у которого хвост после второго шага — всего 500 сэмплов (0.03 с).
        let step = maximum - overlap
        let length = step * 2 + 500
        let windows = SenseVoiceChunkingLogic.windows(sampleCount: length)

        let tail = try #require(windows.last)
        #expect(tail.count >= minimum)
        #expect(tail.upperBound == length)
    }

    // MARK: - Дополнение тишиной

    @Test("клип короче 0.2 с дополняется тишиной до нижней границы препроцессора")
    func tooShortClipIsPaddedWithSilence() {
        let samples = [Float](repeating: 0.5, count: 1_000)

        let padded = SenseVoiceChunkingLogic.padded(samples)

        #expect(padded.count == minimum)
        #expect(padded.prefix(1_000).allSatisfy { $0 == 0.5 })
        #expect(padded.dropFirst(1_000).allSatisfy { $0 == 0 })
    }

    @Test("клип нужной длины не трогается, пустой остаётся пустым")
    func longEnoughClipIsLeftAlone() {
        let samples = [Float](repeating: 0.1, count: minimum)

        #expect(SenseVoiceChunkingLogic.padded(samples).count == minimum)
        #expect(SenseVoiceChunkingLogic.padded([]).isEmpty)
    }

    // MARK: - Склейка

    @Test("повтор на шве выбрасывается один раз, а не остаётся дважды")
    func seamDuplicateIsDropped() {
        let merged = SenseVoiceChunkingLogic.merge([
            "models that once needed a data center",
            "needed a data center now fit in a few hundred megabytes"
        ])

        #expect(merged == "models that once needed a data center now fit in a few hundred megabytes")
    }

    @Test("окна без общих слов склеиваются подряд, ничего не теряя")
    func windowsWithoutOverlapAreConcatenated() {
        let merged = SenseVoiceChunkingLogic.merge(["первое окно", "второе окно речи"])

        #expect(merged == "первое окно второе окно речи")
    }

    @Test("совпадение ищется без оглядки на регистр и точки, а в текст идут слова модели")
    func overlapIgnoresCaseAndPunctuationButKeepsOriginalWords() {
        let merged = SenseVoiceChunkingLogic.merge([
            "the trade offs are familiar.",
            "Are familiar to anyone who has shipped software"
        ])

        #expect(merged == "the trade offs are familiar. to anyone who has shipped software")
    }

    @Test("пустые окна не оставляют лишних пробелов")
    func emptyWindowsDoNotLeaveGaps() {
        #expect(SenseVoiceChunkingLogic.merge(["", "речь", "", "пошла"]) == "речь пошла")
        #expect(SenseVoiceChunkingLogic.merge([]).isEmpty)
        #expect(SenseVoiceChunkingLogic.merge(["", ""]).isEmpty)
    }

    @Test("обрывок слова в начале окна выбрасывается вместе с повтором")
    func brokenWordAtTheSeamIsDropped() {
        // Ровно то, что вернула модель на живой 94-секундной записи: окно началось посреди
        // слова «english», и дословное сравнение шва не находило.
        let merged = SenseVoiceChunkingLogic.merge([
            "a plain sample of continuous english speech long enough",
            "glish long enough that the loading time of the model does not dominate"
        ])

        #expect(merged == "a plain sample of continuous english speech long enough that the loading "
            + "time of the model does not dominate")
    }

    @Test("обрывок в конце предыдущего окна тоже не остаётся в тексте")
    func brokenWordAtTheEndOfPreviousWindowIsDropped() {
        let merged = SenseVoiceChunkingLogic.merge([
            "measured on different chips with different aud",
            "with different audio and often with settings tuned"
        ])

        #expect(merged == "measured on different chips with different audio and often with settings tuned")
    }

    @Test("поправка на обрывок не срабатывает от одного случайно совпавшего слова")
    func singleAccidentalMatchDoesNotEatNeighbours() {
        // «и» совпало случайно: шва здесь нет, и выбрасывать вокруг него ничего нельзя.
        let merged = SenseVoiceChunkingLogic.merge([
            "первое окно про хлеб и",
            "мясо и второе окно про соль"
        ])

        #expect(merged == "первое окно про хлеб и мясо и второе окно про соль")
    }

    @Test("перекрытие в полтора десятка слов снимается целиком, а не наполовину")
    func longOverlapIsFullyRemoved() {
        let first = (1...20).map { "слово\($0)" }
        let second = (6...25).map { "слово\($0)" }

        let merged = SenseVoiceChunkingLogic.merge([
            first.joined(separator: " "),
            second.joined(separator: " ")
        ])

        #expect(merged == (1...25).map { "слово\($0)" }.joined(separator: " "))
    }

    @Test("полностью совпавшие окна не дают текст дважды")
    func identicalWindowsAreNotDoubled() {
        let text = (1...20).map { "слово\($0)" }.joined(separator: " ")

        #expect(SenseVoiceChunkingLogic.merge([text, text]) == text)
    }
}
