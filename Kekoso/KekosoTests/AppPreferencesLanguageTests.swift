//
//  AppPreferencesLanguageTests.swift
//  KekosoTests
//

@testable import Kekoso
import Foundation
import Testing

/// Хранение выбранного языка интерфейса — отдельным сьютом от остальных настроек:
/// `AppPreferencesTests` уже упирался в предел длины типа, который держит swiftlint.
@Suite("AppPreferences — язык интерфейса")
struct AppPreferencesLanguageTests {
    /// Отдельный suite `UserDefaults` на каждый тест — тем же приёмом, что в
    /// `AppPreferencesTests`: настройки пользователя трогать нельзя даже в тестах.
    private func makeIsolatedDefaults() -> (UserDefaults, () -> Void) {
        let name = "app.kekoso.tests.language.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else {
            fatalError("не удалось создать изолированный UserDefaults")
        }
        return (defaults, { defaults.removePersistentDomain(forName: name) })
    }

    @Test("по умолчанию язык интерфейса не выбран — приложение следует системе")
    func interfaceLanguageDefaultsToSystem() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        #expect(AppPreferences(defaults: defaults).interfaceLanguage == nil)
    }

    @Test("выбранный язык интерфейса переживает перезапуск", arguments: AppLanguage.allCases)
    func interfaceLanguageRoundTrips(language: AppLanguage) {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        prefs.interfaceLanguage = language

        #expect(AppPreferences(defaults: defaults).interfaceLanguage == language)
    }

    @Test("возврат к «как в системе» стирает запись, а не пишет пустую строку")
    func resettingInterfaceLanguageRemovesTheEntry() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        prefs.interfaceLanguage = .japanese
        prefs.interfaceLanguage = nil

        #expect(prefs.interfaceLanguage == nil)
        #expect(defaults.object(forKey: "interfaceLanguage") == nil)
    }

    @Test("неизвестный код языка читается как «как в системе», а не как пустой интерфейс")
    func unknownInterfaceLanguageDegradesToSystem() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        defaults.set("klingon", forKey: "interfaceLanguage")

        #expect(AppPreferences(defaults: defaults).interfaceLanguage == nil)
    }
}
