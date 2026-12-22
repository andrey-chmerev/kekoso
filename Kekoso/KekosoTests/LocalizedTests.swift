//
//  LocalizedTests.swift
//  KekosoTests
//

@testable import Kekoso
import Foundation
import Testing

@Suite("Язык интерфейса")
struct LocalizedTests {
    @Test("выбранный язык побеждает язык системы")
    func explicitChoiceWins() {
        #expect(Localized.resolved(preference: .japanese) == .japanese)
        #expect(Localized.resolved(preference: .german) == .german)
    }

    @Test("«как в системе» отдаёт язык системы, а не английский по умолчанию")
    func systemChoiceFollowsSystem() {
        // Настройка не выбрана — язык обязан прийти из системы; какой именно, зависит от
        // машины, поэтому проверяется само равенство, а не конкретный кейс.
        #expect(Localized.resolved(preference: nil) == Localized.systemLanguage())
    }

    @Test("региональная локаль системы подбирает базовый язык каталога")
    func regionalSystemLocaleMatchesBaseLanguage() {
        // pt-BR и pt-PT оба обязаны попасть в `pt`: именно ради этого код языка базовый,
        // а не бразильский (см. doc-комментарий `AppLanguage`).
        #expect(Localized.systemLanguage(preferred: ["pt-BR"]) == .portuguese)
        #expect(Localized.systemLanguage(preferred: ["pt-PT"]) == .portuguese)
        #expect(Localized.systemLanguage(preferred: ["de-AT"]) == .german)
        #expect(Localized.systemLanguage(preferred: ["ru-RU"]) == .russian)
    }

    @Test("упрощённый китайский узнаётся по письменности, а традиционный не подменяется им")
    func chineseScriptIsRespected() {
        #expect(Localized.systemLanguage(preferred: ["zh-Hans-CN"]) == .chineseSimplified)
        #expect(Localized.systemLanguage(preferred: ["zh-Hant-TW"]) != .chineseSimplified)
    }

    @Test("язык, которого в каталоге нет, деградирует в английский")
    func unknownSystemLanguageFallsBackToEnglish() {
        #expect(Localized.systemLanguage(preferred: ["sv-SE"]) == .fallback)
        #expect(Localized.systemLanguage(preferred: []) == .fallback)
    }

    @Test("под тестами язык всегда английский — прогон не зависит от языка машины")
    func testsAlwaysRunInEnglish() {
        #expect(Localized.language == .english)
    }

    @Test("каждому языку каталога отвечает своя локализация в бандле", arguments: AppLanguage.allCases)
    func bundleCarriesEveryLanguage(language: AppLanguage) {
        // Без `.lproj` в сборке выбор языка молча оставлял бы человека на английском —
        // проверка ловит и забытый `knownRegions`, и ресурс, выпавший из таргета.
        #expect(Bundle.main.path(forResource: language.rawValue, ofType: "lproj") != nil)
    }

    @Test("строка переводится на каждый язык, а не остаётся английской", arguments: AppLanguage.allCases)
    func everyLanguageTranslatesAKnownKey(language: AppLanguage) {
        let translated = Localized.text("Cancel", language: language)
        #expect(!translated.isEmpty)
        if language != .english {
            #expect(translated != "Cancel")
        } else {
            #expect(translated == "Cancel")
        }
    }

    @Test("подстановка доезжает до переведённой строки")
    func interpolationSurvivesTranslation() {
        let text = Localized.text("Version \("1.0 (1)")", language: .german)
        #expect(text == "Version 1.0 (1)")
        let russian = Localized.text("Version \("2.0")", language: .russian)
        #expect(russian == "Версия 2.0")
    }

    @Test("самоназвания языков не переводятся и не пустуют", arguments: AppLanguage.allCases)
    func titlesAreEndonyms(language: AppLanguage) {
        #expect(!language.title.isEmpty)
        #expect(language.locale.identifier == language.rawValue)
    }

    @Test("во всех языках переведено одинаковое число строк — ни одного пропуска")
    func everyLanguageCoversTheWholeCatalogue() throws {
        // Ловит ровно ту ошибку, которую иначе находят глазами по одному экрану за раз:
        // строку, добавленную в код, но не добавленную в перевод. Английский из сравнения
        // исключён намеренно — он исходный язык каталога, и его `.lproj` несёт только те
        // немногие строки, которые переводу не подлежат (имена, адреса, образец ключа);
        // остальные резолвятся самим ключом.
        let counts = try AppLanguage.allCases
            .filter { $0 != .english }
            .map { (language: $0, count: try Self.stringsCount(for: $0)) }
        let expected = try #require(counts.map(\.count).max())

        #expect(expected > 500, "каталог подозрительно мал: \(expected) строк")
        for entry in counts {
            #expect(
                entry.count == expected,
                "в \(entry.language.rawValue) переведено \(entry.count) строк из \(expected)"
            )
        }
    }

    /// Сколько строк лежит в скомпилированном `Localizable.strings` этого языка.
    private static func stringsCount(for language: AppLanguage) throws -> Int {
        let url = try #require(
            Bundle.main.url(
                forResource: "Localizable",
                withExtension: "strings",
                subdirectory: "\(language.rawValue).lproj"
            ),
            "в бандле нет Localizable.strings для \(language.rawValue)"
        )
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let table = try #require(plist as? [String: String])
        return table.count
    }

    @Test("порядок пикера начинается с латиницы и кончается восточноазиатскими")
    func pickerOrderIsStable() {
        #expect(AppLanguage.allCases.first == .german)
        #expect(AppLanguage.allCases.last == .korean)
        #expect(AppLanguage.allCases.count == 10)
    }

    @Test("у каждого ключа каталога есть все девять локализаций")
    func everyKeyHasEveryLanguage() throws {
        // Источник — сам `Localizable.xcstrings` на диске, а не скомпилированный бандл теста:
        // `xcodebuild` не перегенерирует каталог между прогонами, и ключ, добавленный в код,
        // но забытый в JSON, здесь ловится сразу, а не спустя сборку релиза на другой машине.
        let data = try Data(contentsOf: Self.catalogURL())
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        let requiredLanguages = AppLanguage.allCases.filter { $0 != .english }.map(\.rawValue)

        var offenders: [String] = []
        for (key, entry) in catalog.strings {
            // `shouldTranslate == false` — имена и технические образцы (`Kekoso`, `MCP`,
            // `sk-or-v1-…`): у них нет `localizations` вовсе, и это законно, не пропуск.
            guard entry.shouldTranslate != false else { continue }
            let missing = requiredLanguages.filter { language in
                guard let unit = entry.localizations?[language]?.stringUnit else { return true }
                return unit.state != "translated" || unit.value.isEmpty
            }
            if !missing.isEmpty {
                offenders.append("\(key) [\(missing.joined(separator: ", "))]")
            }
        }
        let report = offenders.sorted().joined(separator: "; ")
        #expect(offenders.isEmpty, "ключи без полного набора локализаций: \(report)")
    }

    /// Путь к `Localizable.xcstrings` от `#filePath` этого тестового файла — тот же приём,
    /// что `appSourcesDirectory()` в `YouTubeAudioSourceTests`: источник истины — файл на
    /// диске, а не то, что успел скомпилировать Xcode в бандл теста.
    private static func catalogURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Kekoso")
            .appendingPathComponent("Localizable.xcstrings")
    }

    /// Срез формата `Localizable.xcstrings`, нужный только для проверки полноты: реальный
    /// файл несёт больше полей (`sourceLanguage`, `extractionState`, `version`), но тест
    /// они не касаются, а `Decodable` не требует объявлять то, что не читается.
    private struct Catalog: Decodable {
        let strings: [String: CatalogEntry]
    }

    private struct CatalogEntry: Decodable {
        let shouldTranslate: Bool?
        let localizations: [String: CatalogLocalization]?
    }

    private struct CatalogLocalization: Decodable {
        let stringUnit: CatalogStringUnit?
    }

    private struct CatalogStringUnit: Decodable {
        let state: String
        let value: String
    }
}
