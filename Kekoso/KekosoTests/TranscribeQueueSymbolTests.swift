//
//  TranscribeQueueSymbolTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты значков строки очереди — тип источника и исход. Отдельным сьютом по той же причине,
/// что порядок показа и удаление: тело `TranscribeViewLogicTests` держится на границе базового
/// долга swiftlint.
@Suite("Значки строки очереди (TranscribeViewLogic)")
struct TranscribeViewLogicSymbolTests {
    @Test("у видеофайла значок плёнки, у звука — волна")
    func videoAndAudioHaveDifferentSymbols() {
        let video = JobSource.file(URL(fileURLWithPath: "/tmp/ScreenRecorderProject74.mp4"))
        let audio = JobSource.file(URL(fileURLWithPath: "/tmp/lecture.mp3"))

        #expect(TranscribeViewLogic.sourceSymbol(for: video) == "film")
        #expect(TranscribeViewLogic.sourceSymbol(for: audio) == "waveform")
    }

    @Test("расширение видео узнаётся в любом регистре")
    func videoExtensionIsRecognisedCaseInsensitively() {
        let shouty = JobSource.file(URL(fileURLWithPath: "/tmp/CLIP.MOV"))

        #expect(TranscribeViewLogic.sourceSymbol(for: shouty) == "film")
    }

    @Test("у ссылки свой значок — она не файл на диске")
    func linkHasItsOwnSymbol() {
        let link = JobSource.link(URL(string: "https://youtube.com/watch?v=abc")!)

        #expect(TranscribeViewLogic.sourceSymbol(for: link) == "link")
    }

    @Test("исход задачи получает свой значок, активные фазы — нет")
    func onlyTerminalStatesHaveSymbols() {
        #expect(TranscribeViewLogic.stateSymbol(for: .done) == "checkmark.circle.fill")
        #expect(TranscribeViewLogic.stateSymbol(for: .failed("boom")) == "exclamationmark.triangle.fill")
        #expect(TranscribeViewLogic.stateSymbol(for: .cancelled) == "slash.circle")
        #expect(TranscribeViewLogic.stateSymbol(for: .waiting) == nil)
        #expect(TranscribeViewLogic.stateSymbol(for: .preparing(0.4)) == nil)
        #expect(TranscribeViewLogic.stateSymbol(for: .running(0.4)) == nil)
    }

    @Test("успех и отказ различаются не только цветом — у них разные значки и разные слова")
    func successAndFailureDifferBeyondColour() {
        #expect(TranscribeViewLogic.stateSymbol(for: .done) != TranscribeViewLogic.stateSymbol(for: .failed("boom")))
        #expect(TranscribeViewLogic.statusText(for: .done) != TranscribeViewLogic.statusText(for: .failed("boom")))
    }
}
