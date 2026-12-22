//
//  AppearanceLogicTests.swift
//  KekosoTests
//

@testable import Kekoso
import SwiftUI
import Testing

@Suite("Выбор оформления")
struct AppearanceLogicTests {
    @Test("тип результата неопциональный — компилируется без if let")
    func resultIsNonOptional() {
        let scheme: ColorScheme = AppearanceLogic.scheme(for: .system, systemIsDark: true)
        #expect(scheme == .dark)
    }

    @Test(".dark всегда даёт .dark независимо от системной схемы", arguments: [true, false])
    func darkSettingAlwaysDark(systemIsDark: Bool) {
        #expect(AppearanceLogic.scheme(for: .dark, systemIsDark: systemIsDark) == .dark)
    }

    @Test(".light всегда даёт .light независимо от системной схемы", arguments: [true, false])
    func lightSettingAlwaysLight(systemIsDark: Bool) {
        #expect(AppearanceLogic.scheme(for: .light, systemIsDark: systemIsDark) == .light)
    }

    @Test(".system следует за тёмной системной схемой")
    func systemFollowsDarkSystem() {
        #expect(AppearanceLogic.scheme(for: .system, systemIsDark: true) == .dark)
    }

    @Test(".system следует за светлой системной схемой")
    func systemFollowsLightSystem() {
        #expect(AppearanceLogic.scheme(for: .system, systemIsDark: false) == .light)
    }

    @Test(
        "подпись варианта соответствует словам System Settings → Appearance",
        arguments: [
            (AppearanceSetting.system, "Auto"),
            (AppearanceSetting.light, "Light"),
            (AppearanceSetting.dark, "Dark")
        ]
    )
    func titleMatchesSystemSettingsWording(setting: AppearanceSetting, expected: String) {
        #expect(AppearanceLogic.title(for: setting) == expected)
    }

    @Test("ordered содержит все кейсы AppearanceSetting — новый кейс не выпадет из пикера молча")
    func orderedContainsAllCases() {
        #expect(Set(AppearanceLogic.ordered) == Set(AppearanceSetting.allCases))
    }

    @Test("ordered идёт в порядке system, light, dark — как в системных настройках")
    func orderedMatchesSystemSettingsOrder() {
        #expect(AppearanceLogic.ordered == [.system, .light, .dark])
    }

    /// Миниатюра «Auto» обязана показывать обе половины: это единственное, что отличает её
    /// от «Light» и «Dark» на глаз. Если список схлопнется до одной схемы, плашка станет
    /// неотличима от соседней, и выбор снова придётся читать словами.
    @Test("Auto показывает обе схемы, Light и Dark — по одной")
    func previewSchemesPerSetting() {
        #expect(AppearanceLogic.previewSchemes(for: .system) == [.light, .dark])
        #expect(AppearanceLogic.previewSchemes(for: .light) == [.light])
        #expect(AppearanceLogic.previewSchemes(for: .dark) == [.dark])
    }
}
