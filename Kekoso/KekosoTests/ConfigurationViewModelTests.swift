//
//  ConfigurationViewModelTests.swift
//  KekosoTests
//

import Foundation
// SwiftUI — ради `LocalizedStringKey`: заголовки и подписи строк раздела теперь ключи
// каталога переводов, а не готовые строки, и сравниваются с литералом того же типа.
import SwiftUI
import Testing
@testable import Kekoso

/// Тесты раздела настроек: что можно назначить хоткеем, о чём предупредить и что делает
/// переоткрытие онбординга.
@MainActor
@Suite("Настройки (ConfigurationLogic)")
struct ConfigurationViewModelTests {
    private struct Storage {
        let preferences: AppPreferences
        let defaults: UserDefaults
        let suiteName: String

        init() {
            let suiteName = "app.kekoso.tests.configuration.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                fatalError("не удалось создать suite UserDefaults для теста")
            }
            self.suiteName = suiteName
            self.defaults = defaults
            self.preferences = AppPreferences(defaults: defaults)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    // MARK: - Раздел Keyboard Shortcuts

    @Test("В настройках остаются пять общих сочетаний, перевод назначается в профиле")
    func shortcutSectionShowsFiveRows() {
        let rows = ShortcutSectionLogic.rows

        #expect(rows.map(\.id) == [
            .toggleRecording, .cancelRecording, .pushToTalk, .mouse, .callRecording
        ])
        #expect(!rows.contains { $0.id == .translateDictation })
        #expect(rows.first { $0.id == .callRecording }?.title == "Call Recording")
        #expect(rows.first { $0.id == .callRecording }?.caption == "Records system audio and your microphone")
        #expect(rows.first { $0.id == .toggleRecording }?.title == "Toggle Recording")
        #expect(rows.first { $0.id == .toggleRecording }?.caption == "Starts and stops recording")
        #expect(rows.first { $0.id == .cancelRecording }?.title == "Cancel Recording")
        #expect(rows.first { $0.id == .cancelRecording }?.caption == "Discards the active recording")
        #expect(rows.first { $0.id == .pushToTalk }?.title == "Push to Talk")
        #expect(rows.first { $0.id == .mouse }?.title == "Mouse shortcut")
    }

    /// AC1: на чистой установке Toggle Recording показывает `Right ⌘`, Cancel Recording — Esc,
    /// а Push to Talk и Mouse shortcut остаются пустыми (`Record shortcut`).
    @Test("дефолты чистой установки соответствуют AC1")
    func defaultsMatchAC1() {
        let defaults = ShortcutBindings.default

        #expect(defaults.bindings[.toggleRecording] == .modifier(keyCode: HotkeyKeyCode.rightCommand))
        #expect(defaults.bindings[.cancelRecording] == .combination(keyCode: HotkeyKeyCode.escape, modifiers: 0))
        #expect(defaults.bindings[.pushToTalk] == nil)
        #expect(defaults.bindings[.mouse] == nil)
    }

    /// Раздел ничего не хранит сам: запись сочетания пишет в `AppPreferences.shortcuts`, и
    /// значение переживает пересоздание раздела — тот же путь, что у вида окна записи.
    @Test("запись сочетания доезжает до AppPreferences и переживает пересоздание раздела")
    func shortcutAssignmentSurvivesRecreation() {
        let storage = Storage()
        defer { storage.cleanUp() }

        var preferences = storage.preferences
        var bindings = preferences.shortcuts
        bindings.bindings[.pushToTalk] = .modifier(keyCode: HotkeyKeyCode.function)
        preferences.shortcuts = bindings

        let reloaded = AppPreferences(defaults: storage.defaults).shortcuts
        #expect(reloaded.bindings[.pushToTalk] == .modifier(keyCode: HotkeyKeyCode.function))
        // Остальные слоты не тронуты той же записью.
        #expect(reloaded.bindings[.toggleRecording] == ShortcutBindings.default.bindings[.toggleRecording])
    }

    /// Поле 2026-09-01: приложение не получило Accessibility после переустановки, тап не
    /// поднялся (`hotkey monitor failed to start: accessibilityPermissionMissing`), а раздел
    /// продолжал показывать назначенные сочетания как рабочие — единственный экран, на котором
    /// человек проверяет свои хоткеи, молчал о том, что ни один из них не сработает.
    @Test("без Accessibility раздел предупреждает, что сочетания не сработают")
    func shortcutsWarnWhenAccessibilityIsMissing() {
        let warning = ShortcutAccessLogic.warning(accessibility: .denied)

        #expect(warning != nil)
        #expect(warning?.contains("Accessibility") == true, "человеку названо, какого именно доступа не хватает")
    }

    @Test("с выданным Accessibility раздел молчит")
    func shortcutsStaySilentWhenAccessibilityIsGranted() {
        // Постоянная плашка «а вдруг чего-то не хватает» научила бы не читать предупреждения
        // ровно к тому моменту, когда они нужны.
        #expect(ShortcutAccessLogic.warning(accessibility: .authorized) == nil)
    }

    @Test("«ещё не спрашивали» предупреждает так же, как явный отказ")
    func undeterminedAccessibilityWarnsToo() {
        // У Accessibility система не различает «не спрашивали» и «отказано» (см.
        // `PermissionStatus`), но даже если бы различала — сочетания не работают в обоих
        // случаях одинаково, и молчать во втором значило бы врать.
        #expect(ShortcutAccessLogic.warning(accessibility: .notDetermined) != nil)
    }

    // MARK: - Устройство ввода

    @Test("отсутствие устройств ввода называется словами, а не пустотой")
    func absentDeviceIsNamed() {
        #expect(ConfigurationLogic.deviceTitle(nil) == "No input device")
    }

    @Test("устройство подписано именем")
    func deviceIsNamed() {
        let device = AudioInputDevice(id: 74, uid: "AirPods-Pro-1A2B", name: "AirPods Pro", isDefault: false)

        #expect(ConfigurationLogic.deviceTitle(device).contains("AirPods Pro"))
    }

    // MARK: - Сохранение настроек

    @Test("выбор устройства переживает перезапуск")
    func deviceSelectionSurvivesRelaunch() {
        let storage = Storage()
        defer { storage.cleanUp() }

        var mutable = storage.preferences
        mutable.inputDeviceUID = "AirPods-Pro-1A2B"

        #expect(AppPreferences(defaults: storage.defaults).inputDeviceUID == "AirPods-Pro-1A2B")
    }

    // MARK: - Переоткрытие онбординга

    @Test("переоткрытие онбординга не трогает ни назначения хоткея, ни устройство")
    func restartingOnboardingKeepsSettings() {
        let storage = Storage()
        defer { storage.cleanUp() }

        var mutable = storage.preferences
        mutable.shortcuts = ShortcutBindings(bindings: [
            .toggleRecording: .modifier(keyCode: HotkeyKeyCode.function)
        ])
        mutable.inputDeviceUID = "AirPods-Pro-1A2B"

        OnboardingFlow(preferences: storage.preferences).restart()

        let after = AppPreferences(defaults: storage.defaults)
        #expect(after.shortcuts.bindings[.toggleRecording] == .modifier(keyCode: HotkeyKeyCode.function))
        #expect(after.inputDeviceUID == "AirPods-Pro-1A2B")
        #expect(!after.onboardingCompleted)
        #expect(after.onboardingStage == .welcome)
    }

    // MARK: - URL настроек звука

    @Test("URL настроек звука парсится и ведёт на панель Sound, а не на другую панель")
    func soundSettingsURLResolvesToTheSoundPanel() {
        let url = ConfigurationLogic.soundSettingsURL

        #expect(url != nil, "опечатка в схеме URL сделала бы кнопку молча нерабочей")
        #expect(url?.scheme == "x-apple.systempreferences")
        #expect(url?.absoluteString == "x-apple.systempreferences:com.apple.Sound-Settings.extension")
    }

    // MARK: - Обновления (R6, AC7)

    /// Дублёр апдейтера: раздел настроек обязан работать поверх протокола, а не поверх Sparkle.
    @MainActor
    private final class FakeUpdater: UpdateChecking {
        var canCheckForUpdates: Bool
        var automaticallyChecksForUpdates: Bool
        var isUpdateSessionInProgress = false
        private(set) var checkCount = 0

        init(canCheckForUpdates: Bool = true, automaticallyChecksForUpdates: Bool = true) {
            self.canCheckForUpdates = canCheckForUpdates
            self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }

        func checkForUpdates() { checkCount += 1 }
    }

    @Test("переключатель показывает то, что стоит у апдейтера, а не собственную копию")
    func toggleReflectsUpdaterValue() {
        let updater = FakeUpdater(automaticallyChecksForUpdates: false)

        #expect(!ConfigurationLogic.automaticUpdates(of: updater))

        updater.automaticallyChecksForUpdates = true

        #expect(ConfigurationLogic.automaticUpdates(of: updater))
    }

    @Test("переключение пишется прямо в апдейтер", arguments: [true, false])
    func togglingWritesStraightToUpdater(isOn: Bool) {
        let updater = FakeUpdater(automaticallyChecksForUpdates: !isOn)

        ConfigurationLogic.applyAutomaticUpdates(isOn, to: updater)

        #expect(updater.automaticallyChecksForUpdates == isOn)
    }

    @Test("настройка автопроверки не заводит вторую копию в AppPreferences")
    func automaticUpdatesHasNoSecondSourceOfTruth() {
        let storage = Storage()
        defer { storage.cleanUp() }
        let updater = FakeUpdater(automaticallyChecksForUpdates: false)

        ConfigurationLogic.applyAutomaticUpdates(true, to: updater)

        let keys = storage.defaults.dictionaryRepresentation().keys.map { $0.lowercased() }
        #expect(!keys.contains { $0.contains("update") })
    }

    @Test("без апдейтера раздел не врёт: переключатель выключен, ручная проверка недоступна")
    func sectionDegradesWhenUpdaterIsAbsent() {
        #expect(!ConfigurationLogic.automaticUpdates(of: nil))
        #expect(!ConfigurationLogic.canCheckNow(nil))
    }

    @Test("пока проверка идёт, кнопка ручной проверки задизейблена")
    func manualCheckIsDisabledWhileCheckIsRunning() {
        let busy = FakeUpdater(canCheckForUpdates: false)
        let idle = FakeUpdater(canCheckForUpdates: true)

        #expect(!ConfigurationLogic.canCheckNow(busy))
        #expect(ConfigurationLogic.canCheckNow(idle))
    }

    // MARK: - Вид окна записи (R2)

    /// AC1: на чистых настройках раздел показывает выбранным `Classic` — вид по умолчанию,
    /// а не первый попавшийся вариант списка.
    @Test("на чистых настройках выбран классический вид окна записи")
    func recordingWindowStartsOnClassic() {
        let storage = Storage()
        defer { storage.cleanUp() }

        #expect(storage.preferences.recordingWindow == .classic)
        #expect(RecordingWindowLogic.ordered.first == .classic)
    }

    /// Раздел ничего не хранит сам: он пишет в `AppPreferences`, а панель перечитывает
    /// настройку при показе. Проверяется весь путь на том же хранилище, что у раздела.
    @Test("выбор вида окна записи доезжает до хранилища и переживает пересоздание раздела")
    func recordingWindowSelectionSurvivesRecreation() {
        let storage = Storage()
        defer { storage.cleanUp() }

        var preferences = storage.preferences
        preferences.recordingWindow = .none

        #expect(AppPreferences(defaults: storage.defaults).recordingWindow == .none)
    }

    /// Плашек ровно столько, сколько видов: список в разделе строится из `ordered`, и
    /// забытый вариант остался бы недоступным человеку, не сломав ни одного другого теста.
    @Test("раздел показывает плашку для каждого вида окна записи")
    func everyStyleGetsItsOwnOption() {
        #expect(RecordingWindowLogic.ordered.count == RecordingWindowStyle.allCases.count)
        #expect(Set(RecordingWindowLogic.ordered) == Set(RecordingWindowStyle.allCases))
    }
}
