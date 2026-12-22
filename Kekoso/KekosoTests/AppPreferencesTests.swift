//
//  AppPreferencesTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation

@Suite("AppPreferences — стадия онбординга и настройки")
struct AppPreferencesTests {
    /// Создаёт изолированный `UserDefaults` на уникальном suite для каждого теста
    /// и возвращает его вместе с колбэком очистки, чтобы тесты не влияли друг на друга.
    private func makeIsolatedDefaults() -> (UserDefaults, () -> Void) {
        let suiteName = "AppPreferencesTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Не удалось создать UserDefaults(suiteName:) для теста")
            return (.standard, {})
        }
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    @Test("OnboardingStage.allCases даёт ровно пять шагов в правильном порядке")
    func onboardingStageOrder() {
        #expect(OnboardingStage.allCases == [
            .welcome, .permissions, .microphone, .model, .shortcut
        ])
        #expect(OnboardingStage.allCases.count == 5)
    }

    @Test("значения по умолчанию: онбординг не пройден, устройство ввода не выбрано")
    func defaults() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let prefs = AppPreferences(defaults: defaults)

        #expect(prefs.onboardingStage == .welcome)
        #expect(prefs.onboardingCompleted == false)
        #expect(prefs.inputDeviceUID == nil)
    }

    @Test("значения переживают пересоздание объекта AppPreferences")
    func valuesSurviveRecreation() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        prefs.onboardingStage = .microphone
        prefs.onboardingCompleted = true
        prefs.inputDeviceUID = "device-uid-123"

        let reloaded = AppPreferences(defaults: defaults)

        #expect(reloaded.onboardingStage == .microphone)
        #expect(reloaded.onboardingCompleted == true)
        #expect(reloaded.inputDeviceUID == "device-uid-123")
    }

    @Test("мусорное значение onboardingStage в дефолтах деградирует в .welcome, а не крешит")
    func unknownOnboardingStageDegradesToDefault() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        defaults.set("legacy-garbage-value", forKey: "onboardingStage")

        let prefs = AppPreferences(defaults: defaults)
        #expect(prefs.onboardingStage == .welcome)
    }

    @Test("период статистики по умолчанию — текущая неделя и переживает перезапуск")
    func statsPeriodDefaultsToThisWeekAndPersists() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        #expect(prefs.statsPeriod == .thisWeek)

        prefs.statsPeriod = .lastMonth

        #expect(AppPreferences(defaults: defaults).statsPeriod == .lastMonth)
    }

    @Test("мусорное значение statsPeriod деградирует в .thisWeek, а не крешит")
    func unknownStatsPeriodDegradesToDefault() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        defaults.set("legacy-garbage-value", forKey: "statsPeriod")

        #expect(AppPreferences(defaults: defaults).statsPeriod == .thisWeek)
    }

    @Test("inputDeviceUID можно сбросить обратно в nil (системное устройство по умолчанию)")
    func inputDeviceUIDCanBeResetToNil() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        prefs.inputDeviceUID = "device-uid-123"
        #expect(prefs.inputDeviceUID == "device-uid-123")

        prefs.inputDeviceUID = nil
        #expect(prefs.inputDeviceUID == nil)
    }

    @Test("activeModelIdentifier отсутствует по умолчанию и переживает пересоздание объекта")
    func activeModelIdentifierSurvivesRecreation() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        #expect(prefs.activeModelIdentifier == nil)

        prefs.activeModelIdentifier = "whisper-base-q5"
        #expect(AppPreferences(defaults: defaults).activeModelIdentifier == "whisper-base-q5")
    }

    @Test("запись nil в activeModelIdentifier удаляет ключ, а не пишет мусор")
    func activeModelIdentifierNilRemovesKey() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        prefs.activeModelIdentifier = "whisper-base-q5"
        #expect(defaults.object(forKey: "activeModelIdentifier") != nil)

        prefs.activeModelIdentifier = nil
        #expect(prefs.activeModelIdentifier == nil)
        #expect(defaults.object(forKey: "activeModelIdentifier") == nil)
    }

    @Test("оформление по умолчанию — .dark на чистом хранилище")
    func appearanceDefaultsToDark() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        #expect(AppPreferences(defaults: defaults).appearance == .dark)
    }

    @Test(
        "запись/чтение всех трёх значений оформления переживает пересоздание объекта",
        arguments: [AppearanceSetting.system, .light, .dark]
    )
    func appearanceRoundTrips(setting: AppearanceSetting) {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        prefs.appearance = setting

        #expect(AppPreferences(defaults: defaults).appearance == setting)
    }

    /// Основание, на котором держится живое переключение темы: `AdaptiveColorSchemeModifier`
    /// перечитывает настройку по `UserDefaults.didChangeNotification`, и если бы запись через
    /// `AppPreferences` этого уведомления не публиковала, переключатель в Конфигурации не
    /// доезжал бы до уже открытого окна — молча, без единого падающего теста. Проверяется
    /// именно тот объект хранилища, в который идёт запись: уведомление адресное.
    @Test("запись оформления публикует UserDefaults.didChangeNotification")
    func appearanceWritePublishesChangeNotification() async {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)

        await confirmation("уведомление об изменении хранилища") { notified in
            let token = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: defaults,
                queue: nil
            ) { _ in notified() }
            defer { NotificationCenter.default.removeObserver(token) }

            prefs.appearance = .light
            // Запас на случай, если уведомление доставляется не синхронно с записью.
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    @Test("мусорное значение appearance в дефолтах деградирует в .dark, а не крешит")
    func unknownAppearanceDegradesToDefault() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        defaults.set("legacy-garbage-value", forKey: "appearance")

        #expect(AppPreferences(defaults: defaults).appearance == .dark)
    }
    // MARK: - Память о подготовленных моделях

    @Test("свежая установка не считает подготовленной ни одну модель")
    func noModelIsPreparedOnAFreshInstall() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let prefs = AppPreferences(defaults: defaults)

        #expect(prefs.preparedModelIdentifiers.isEmpty)
        #expect(prefs.hasPreparedModel("whisper-large-v3-turbo-632mb") == false)
    }

    @Test("отметка о подготовке переживает пересоздание обёртки над хранилищем")
    func preparedModelSurvivesReload() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        AppPreferences(defaults: defaults).markModelPrepared("whisper-large-v3-turbo-632mb")

        // Новая обёртка над тем же хранилищем — то же, что перезапуск приложения: первая
        // подготовка модели платится один раз, и второй раз пугать человека минутами нельзя.
        let reloaded = AppPreferences(defaults: defaults)
        #expect(reloaded.hasPreparedModel("whisper-large-v3-turbo-632mb"))
        #expect(reloaded.hasPreparedModel("sensevoice-small-int8") == false)
    }

    @Test("повторная отметка не задваивает модель в списке")
    func markingTwiceKeepsTheListClean() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }
        let prefs = AppPreferences(defaults: defaults)

        prefs.markModelPrepared("sensevoice-small-int8")
        prefs.markModelPrepared("sensevoice-small-int8")

        #expect(prefs.preparedModelIdentifiers == ["sensevoice-small-int8"])
    }

    @Test("модели запоминаются по отдельности, а не одним флагом на все")
    func modelsAreRememberedIndividually() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }
        let prefs = AppPreferences(defaults: defaults)

        prefs.markModelPrepared("whisper-small-216mb")
        prefs.markModelPrepared("parakeet-tdt-ctc-110m")

        #expect(prefs.preparedModelIdentifiers == ["whisper-small-216mb", "parakeet-tdt-ctc-110m"])
        #expect(prefs.hasPreparedModel("whisper-large-v3-turbo-632mb") == false)
    }

    // MARK: - Вид окна записи

    @Test("вид окна записи по умолчанию — .classic на чистом хранилище")
    func recordingWindowDefaultsToClassic() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        #expect(AppPreferences(defaults: defaults).recordingWindow == .classic)
    }

    @Test(
        "запись/чтение всех трёх видов окна записи переживает пересоздание объекта",
        arguments: [RecordingWindowStyle.classic, .mini, .none]
    )
    func recordingWindowRoundTrips(style: RecordingWindowStyle) {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        prefs.recordingWindow = style

        #expect(AppPreferences(defaults: defaults).recordingWindow == style)
    }

    /// AC17: мусор в хранилище (чужая версия, `defaults write`) не должен ронять показ панели.
    @Test("мусорное значение вида окна записи деградирует в .classic, а не крешит")
    func unknownRecordingWindowDegradesToClassic() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        defaults.set("legacy-garbage-value", forKey: "recordingWindow")

        #expect(AppPreferences(defaults: defaults).recordingWindow == .classic)
    }

    /// Тот же довод, что у оформления: `RecordingPanel` перечитывает настройку при показе, а
    /// раздел настроек — по уведомлению об изменении хранилища. Без публикации уведомления
    /// плашки в Конфигурации застревали бы на прежнем варианте после записи из другого места.
    @Test("запись вида окна записи публикует UserDefaults.didChangeNotification")
    func recordingWindowWritePublishesChangeNotification() async {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)

        await confirmation("уведомление об изменении хранилища") { notified in
            let token = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: defaults,
                queue: nil
            ) { _ in notified() }
            defer { NotificationCenter.default.removeObserver(token) }

            prefs.recordingWindow = .mini
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    // MARK: - Назначения Keyboard Shortcuts

    @Test("назначения по умолчанию — .default на чистом хранилище")
    func shortcutsDefaultOnFreshInstall() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        #expect(AppPreferences(defaults: defaults).shortcuts == .default)
    }

    @Test("записанный набор назначений переживает пересоздание AppPreferences")
    func shortcutsSurviveRecreation() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        let custom = ShortcutBindings(bindings: [
            .toggleRecording: .modifier(keyCode: HotkeyKeyCode.leftOption),
            .pushToTalk: .mouseButton(number: 3)
        ])
        prefs.shortcuts = custom

        #expect(AppPreferences(defaults: defaults).shortcuts == custom)
    }

    @Test("мусорное значение shortcutBindings в дефолтах деградирует в .default, а не крешит")
    func unknownShortcutBindingsDegradeToDefault() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        defaults.set("не json", forKey: "shortcutBindings")

        #expect(AppPreferences(defaults: defaults).shortcuts == .default)
    }

    /// Шаг выбора режима хоткея уходит из онбординга — человек, закрывший приложение ровно
    /// на нём в прежней версии, должен попасть на следующий шаг (`.shortcut`), а не в начало.
    @Test("сохранённая стадия \"hotkeyMode\" читается как .shortcut")
    func hotkeyModeStageMigratesToShortcut() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        defaults.set("hotkeyMode", forKey: "onboardingStage")

        #expect(AppPreferences(defaults: defaults).onboardingStage == .shortcut)
    }

    /// AC12: у человека, обновившегося со старой версии, Toggle Recording оказывается на
    /// правом ⌘ независимо от того, какой режим и keycode он выбирал раньше. Ключи "hotkeyMode"
    /// и "hotkeyKeyCode" — единственный след старой модели в `UserDefaults` на диске у
    /// обновившихся пользователей, и `shortcuts` не должен их знать.
    @Test("значения под старыми ключами hotkeyMode/hotkeyKeyCode не влияют на shortcuts")
    func legacyHotkeyKeysDoNotAffectShortcuts() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        defaults.set("toggle", forKey: "hotkeyMode")
        defaults.set(0x31, forKey: "hotkeyKeyCode")

        #expect(AppPreferences(defaults: defaults).shortcuts == .default)
    }

    // MARK: - Настройки MCP

    @Test("MCP выключен по умолчанию — раздача инструментов агентам не включается сама (R23, AC22)")
    func mcpDisabledByDefault() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        #expect(AppPreferences(defaults: defaults).mcpEnabled == false)
    }

    @Test("mcpEnabled переживает пересоздание объекта AppPreferences")
    func mcpEnabledSurvivesRecreation() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        prefs.mcpEnabled = true

        #expect(AppPreferences(defaults: defaults).mcpEnabled == true)
    }

    // MARK: - Язык распознавания у модели

    @Test("по умолчанию у каждой модели язык Auto")
    func modelLanguageDefaultsToAuto() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let prefs = AppPreferences(defaults: defaults)

        for descriptor in ModelCatalogue.all {
            #expect(prefs.language(forModel: descriptor.identifier) == nil)
        }
        #expect(prefs.modelLanguages.isEmpty)
    }

    @Test("выбранный язык хранится отдельно для каждой модели")
    func modelLanguagesAreStoredPerModel() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let prefs = AppPreferences(defaults: defaults)
        prefs.setLanguage(ASRLanguage(code: "de"), forModel: "whisper-small-216mb")

        #expect(prefs.language(forModel: "whisper-small-216mb") == ASRLanguage(code: "de"))
        #expect(prefs.language(forModel: "parakeet-tdt-0.6b-v3-int8") == nil)
    }

    @Test("возврат к Auto стирает запись, а не пишет строку auto")
    func resettingLanguageRemovesTheEntry() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let prefs = AppPreferences(defaults: defaults)
        prefs.setLanguage(.russian, forModel: "whisper-small-216mb")
        prefs.setLanguage(nil, forModel: "whisper-small-216mb")

        #expect(prefs.language(forModel: "whisper-small-216mb") == nil)
        #expect(prefs.modelLanguages.isEmpty)
    }

    @Test("сохранённый код вне каталога читается как Auto, а не доезжает до движка")
    func unknownStoredCodeDegradesToAuto() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        defaults.set(["whisper-small-216mb": "klingon"], forKey: "modelLanguages")
        let prefs = AppPreferences(defaults: defaults)

        #expect(prefs.language(forModel: "whisper-small-216mb") == nil)
    }
}
// Второй сьют в том же файле: бюджет `type_body_length` (300 строк) у `AppPreferencesTests` был выбран почти целиком ещё до этой задачи.
@Suite("AppPreferences — перевод (R5, R10)")
struct AppPreferencesTranslationTests {
    private func makeIsolatedDefaults() -> (UserDefaults, () -> Void) {
        let suiteName = "AppPreferencesTranslationTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Не удалось создать UserDefaults(suiteName:) для теста")
            return (.standard, {})
        }
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }
    @Test("умолчания перевода: источник авто, цель английский, модель бесплатная, промпт nil")
    func translationDefaults() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }
        let prefs = AppPreferences(defaults: defaults)
        #expect(prefs.translationSourceLanguage == nil)
        #expect(prefs.translationTargetLanguage == .english)
        #expect(prefs.translationModel == TranslationLogic.defaultModel)
        #expect(prefs.translationPrompt == nil)
    }

    @Test("настройки перевода переживают пересоздание и собираются в translationSettings()")
    func translationValuesSurviveRecreationAndSettings() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }
        var prefs = AppPreferences(defaults: defaults)
        prefs.translationSourceLanguage = .russian
        prefs.translationTargetLanguage = ASRLanguage(code: "de")
        prefs.translationModel = "~deepseek/deepseek-flash-latest"
        prefs.translationPrompt = "Переводи дружелюбно"
        let reloaded = AppPreferences(defaults: defaults)
        #expect(reloaded.translationSourceLanguage == .russian)
        #expect(reloaded.translationTargetLanguage == ASRLanguage(code: "de"))
        #expect(reloaded.translationModel == "~deepseek/deepseek-flash-latest")
        #expect(reloaded.translationPrompt == "Переводи дружелюбно")
        #expect(reloaded.translationSettings() == TranslationSettings(
            sourceLanguage: .russian,
            targetLanguage: ASRLanguage(code: "de"),
            model: "~deepseek/deepseek-flash-latest",
            prompt: "Переводи дружелюбно"
        ))
    }

    @Test("мусор в translationTargetLanguage и пустая строка модели деградируют в безопасные умолчания")
    func garbageValuesDegradeToSafeDefaults() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }
        defaults.set("xx", forKey: "translationTargetLanguage")
        defaults.set("", forKey: "translationModel")
        let prefs = AppPreferences(defaults: defaults)
        #expect(prefs.translationTargetLanguage == .english)
        #expect(prefs.translationModel == TranslationLogic.defaultModel)
    }

    @Test("пробельный промпт перевода деградирует в nil, а не хранится пустой строкой")
    func whitespaceTranslationPromptDegradesToNil() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }
        var prefs = AppPreferences(defaults: defaults)
        prefs.translationPrompt = "   \n  "
        #expect(prefs.translationPrompt == nil)
        #expect(defaults.string(forKey: "translationPrompt") == nil)
    }
}
