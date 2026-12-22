//
//  ASRLanguageCatalogueTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso

@Suite("Каталог языков распознавания")
struct ASRLanguageCatalogueTests {
    @Test("коды в каталоге не повторяются")
    func codesAreUnique() {
        let codes = ASRLanguageCatalogue.all.map(\.code)

        #expect(Set(codes).count == codes.count)
    }

    @Test("каталог покрывает девяносто девять языков Whisper")
    func catalogueCoversWhisperLanguages() {
        #expect(ASRLanguageCatalogue.all.count == 99)
        #expect(ASRLanguageCatalogue.whisper.count == 99)
    }

    @Test("кантонского в списке нет — его спецтокен есть не у каждой Whisper каталога")
    func cantoneseIsNotOffered() {
        #expect(ASRLanguageCatalogue.language(forCode: "yue") == nil)
    }

    @Test("у Parakeet v3 ровно двадцать пять языков, и все они есть в каталоге")
    func parakeetLanguagesAreCatalogued() {
        #expect(ASRLanguageCatalogue.parakeetV3.count == 25)
        for language in ASRLanguageCatalogue.parakeetV3 {
            #expect(ASRLanguageCatalogue.entry(for: language) != nil)
        }
    }

    @Test("список отсортирован по английскому имени")
    func cataloguIsSortedByEnglishName() {
        let names = ASRLanguageCatalogue.all.map(\.englishName)

        #expect(names == names.sorted())
    }

    @Test("код разбирается регистронезависимо")
    func codeParsingIgnoresCase() {
        #expect(ASRLanguageCatalogue.language(forCode: "DE") == ASRLanguage(code: "de"))
        #expect(ASRLanguageCatalogue.language(forCode: "ru") == .russian)
    }

    @Test("неизвестный и пустой код деградируют в автоопределение")
    func unknownCodeDegradesToAuto() {
        #expect(ASRLanguageCatalogue.language(forCode: "klingon") == nil)
        #expect(ASRLanguageCatalogue.language(forCode: "") == nil)
        #expect(ASRLanguageCatalogue.language(forCode: nil) == nil)
    }

    @Test("имя языка для интерфейса берётся из каталога")
    func displayNameComesFromCatalogue() {
        #expect(ASRLanguage(code: "de").displayName == "German")
        #expect(ASRLanguage.russian.displayName == "Russian")
    }

    @Test("язык вне каталога называет себя кодом, а не пустой строкой")
    func unknownLanguageShowsItsCode() {
        #expect(ASRLanguage(code: "xx").displayName == "XX")
    }

    @Test("выборка по набору языков идёт в порядке каталога, а не аргумента")
    func entriesFollowCatalogueOrder() {
        let entries = ASRLanguageCatalogue.entries(for: [
            ASRLanguage(code: "ru"),
            ASRLanguage(code: "de"),
            ASRLanguage(code: "en")
        ])

        #expect(entries.map(\.englishName) == ["English", "German", "Russian"])
    }
}
