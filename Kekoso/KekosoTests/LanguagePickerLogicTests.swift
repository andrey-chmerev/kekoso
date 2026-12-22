//
//  LanguagePickerLogicTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso

@Suite("Пикер языка: поиск и порядок")
struct LanguagePickerLogicTests {
    private let whisper = ASRLanguageCatalogue.whisper

    @Test("пустой запрос показывает Auto первой строкой и весь список за ней")
    func emptyQueryShowsAutoFirst() {
        let options = LanguagePickerLogic.options(for: whisper)

        #expect(options.first?.language == nil)
        #expect(options.first?.title == "Auto")
        #expect(options.count == whisper.count + 1)
    }

    @Test("совпадение с начала имени поднимается над вхождением в середине")
    func prefixMatchesOutrankInnerMatches() {
        // «ru» — начало «Russian» и середина «Belarusian»: тот, кто набрал «ru», ждёт русский
        // первой строкой, а не пятой.
        let titles = LanguagePickerLogic.options(for: whisper, query: "ru").map(\.title)

        #expect(titles.first == "Russian")
        #expect(titles.contains("Belarusian"))

        guard let russian = titles.firstIndex(of: "Russian"),
              let belarusian = titles.firstIndex(of: "Belarusian") else {
            Issue.record("По запросу «ru» должны находиться оба языка")
            return
        }
        #expect(russian < belarusian)
    }

    @Test("язык находится по коду")
    func searchByCodeFindsLanguage() {
        let options = LanguagePickerLogic.options(for: whisper, query: "de")

        #expect(options.first?.language == ASRLanguage(code: "de"))
    }

    @Test("поиск не зависит от регистра и лишних пробелов")
    func searchIgnoresCaseAndWhitespace() {
        let padded = LanguagePickerLogic.options(for: whisper, query: "  GerMan ")

        #expect(padded.first?.title == "German")
    }

    @Test("Auto находится по своему имени и не показывается при чужом запросе")
    func autoAppearsOnlyWhenItMatches() {
        let auto = LanguagePickerLogic.options(for: whisper, query: "auto")
        let german = LanguagePickerLogic.options(for: whisper, query: "german")

        #expect(auto.map(\.title) == ["Auto"])
        #expect(!german.contains { $0.language == nil })
    }

    @Test("запрос без совпадений даёт пустой список, а не весь каталог")
    func noMatchesYieldEmptyList() {
        #expect(LanguagePickerLogic.options(for: whisper, query: "zzzz").isEmpty)
    }

    @Test("предлагаются только языки переданной модели")
    func optionsAreLimitedToTheModelLanguages() {
        let options = LanguagePickerLogic.options(for: ASRLanguageCatalogue.parakeetV3)

        #expect(options.count == ASRLanguageCatalogue.parakeetV3.count + 1)
        #expect(!options.contains { $0.language == ASRLanguage(code: "ja") })
    }

    @Test("подпись выбранного значения — имя языка, а у Auto — слово Auto")
    func titleReflectsSelection() {
        #expect(LanguagePickerLogic.title(for: nil) == "Auto")
        #expect(LanguagePickerLogic.title(for: ASRLanguage(code: "sl")) == "Slovenian")
    }

    // MARK: - includesAuto (REV-33)

    @Test("includesAuto: false — Auto отсутствует при пустом запросе")
    func includesAutoFalseHidesAutoOnEmptyQuery() {
        let options = LanguagePickerLogic.options(for: whisper, includesAuto: false)

        #expect(!options.contains { $0.language == nil })
        #expect(options.count == whisper.count)
    }

    @Test("includesAuto: false — Auto не находится даже собственным запросом")
    func includesAutoFalseHidesAutoOnMatchingQuery() {
        let options = LanguagePickerLogic.options(for: whisper, query: "auto", includesAuto: false)

        #expect(options.isEmpty)
    }

    @Test("includesAuto по умолчанию — true, прежнее поведение не меняется")
    func includesAutoDefaultsToTrue() {
        let options = LanguagePickerLogic.options(for: whisper)

        #expect(options.contains { $0.language == nil })
    }
}
