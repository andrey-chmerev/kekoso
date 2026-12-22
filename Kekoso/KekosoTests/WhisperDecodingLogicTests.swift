//
//  WhisperDecodingLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
import WhisperKit
@testable import Kekoso

/// Правило языка для Whisper проверяется здесь, а не через живой движок: веса модели на машине
/// сборки не лежат, а решение о языке принимается до всякого CoreML.
///
/// Главный тест сьюта — первый: без подсказки языка `detectLanguage` обязан быть `true`.
/// Пока он был `false` (значение по умолчанию при `usePrefillPrompt = true`), `language == nil`
/// означало для WhisperKit не «определи сам», а «английский» — русская диктовка возвращалась
/// английским текстом.
@Suite("Выбор языка для Whisper (WhisperDecodingLogic)")
struct WhisperDecodingLogicTests {

    @Test("Без подсказки языка включается автоопределение, а не английский по умолчанию")
    func noHintEnablesDetection() {
        let options = WhisperDecodingLogic.options(for: nil)

        #expect(options.language == nil)
        #expect(options.detectLanguage == true)
    }

    @Test("Русский передаётся кодом ru и отключает лишний проход определения языка")
    func russianHintPassesCode() {
        let options = WhisperDecodingLogic.options(for: .russian)

        #expect(options.language == "ru")
        #expect(options.detectLanguage == false)
    }

    @Test("Английский передаётся кодом en")
    func englishHintPassesCode() {
        let options = WhisperDecodingLogic.options(for: .english)

        #expect(options.language == "en")
        #expect(options.detectLanguage == false)
    }

    @Test("Любой язык каталога передаётся своим кодом, а не только русский с английским")
    func anyCatalogueLanguagePassesItsCode() {
        for entry in ASRLanguageCatalogue.all {
            let options = WhisperDecodingLogic.options(for: entry.language)

            #expect(options.language == entry.code)
            #expect(options.detectLanguage == false)
        }
    }

    @Test("Код вне каталога деградирует в автоопределение, а не ломает промпт")
    func unknownLanguageFallsBackToDetection() {
        let options = WhisperDecodingLogic.options(for: ASRLanguage(code: "klingon"))

        #expect(options.language == nil)
        #expect(options.detectLanguage == true)
    }

    @Test("Задача декодирования — расшифровка, а не перевод на английский")
    func taskIsTranscribeNotTranslate() {
        #expect(WhisperDecodingLogic.options(for: nil).task == .transcribe)
        #expect(WhisperDecodingLogic.options(for: .russian).task == .transcribe)
    }
}
