import Foundation
import Testing
@testable import Kekoso

@MainActor
@Suite("Перенос прежнего перевода в профили")
struct TranslationProfileMigrationTests {
    @Test("При стандартных языках и модели профиль English не дублируется")
    func defaultsStayUntouched() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var preferences = AppPreferences(defaults: defaults)
        preferences.translationTargetLanguage = .english
        preferences.translationModel = TranslationLogic.defaultModel
        let modes = DictationModes(defaults: defaults)
        #expect(modes.profiles.count == DictationMode.presets.count)
        #expect(modes.profiles.filter { $0.name == "English" }.count == 1)
        #expect(modes.active == nil)
        #expect(preferences.shortcuts == .default)
    }

    @Test("Старое сочетание и шаблон принадлежат новому профилю, основной профиль и его правила сохраняются")
    func preservesBindings() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let existing = DictationModes(defaults: defaults)
        var original = try #require(existing.profiles.last)
        original.provider = .codex
        existing.save(original)
        existing.activate(original.id)
        existing.assign(application: "com.apple.mail", to: original.id)
        var preferences = AppPreferences(defaults: defaults)
        let trigger = ShortcutTrigger.combination(keyCode: 49, modifiers: 0xC0000)
        preferences.shortcuts.bindings[.translateDictation] = trigger
        preferences.translationSourceLanguage = .english
        preferences.translationTargetLanguage = .russian
        preferences.translationPrompt = "Translate {{text}} from {{source_language}} to {{target_language}}. Be brief."
        preferences.translationModel = "vendor/model"
        let modes = DictationModes(defaults: defaults)
        let imported = try #require(modes.profiles.last)
        #expect(imported.provider == .openRouter)
        #expect(imported.model == "vendor/model")
        #expect(imported.prompt.contains("from English to Russian. Be brief."))
        #expect(!imported.prompt.contains("{{"))
        #expect(modes.active == original)
        #expect(modes.applications["com.apple.mail"] == original.id)
        #expect(modes.shortcuts.bindings[.translateDictation] == nil)
        #expect(modes.shortcuts.bindings[.profile(imported.id)] == trigger)
        #expect(modes.resolve(action: .profile(imported.id), bundleID: "com.apple.mail") == imported)
        #expect(DictationModes(defaults: defaults).profiles == modes.profiles)
        modes.remove(imported.id)
        #expect(DictationModes(defaults: defaults).profiles == existing.profiles)
        #expect(preferences.shortcuts.bindings[.profile(imported.id)] == nil)
    }

    @Test("Выбранный язык без хоткея переносится без автоматического включения облачного провайдера")
    func inactiveCustomProfile() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var preferences = AppPreferences(defaults: defaults)
        preferences.translationTargetLanguage = .russian
        let modes = DictationModes(defaults: defaults)
        let mode = try #require(modes.profiles.last)
        #expect(mode.prompt.contains("Russian"))
        #expect(!mode.prompt.contains("{{"))
        #expect(mode.provider == .openRouter)
        #expect(modes.active == nil)
        #expect(modes.shortcuts.bindings[.profile(mode.id)] == nil)
    }
}
