//
//  OnboardingFlowTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты машины онбординга. Главное здесь — возобновляемость: она единственная защищает
/// пользователя от повторной загрузки 483 МБ, а отказ проявился бы не у нас, а у него.
@MainActor
@Suite("Онбординг (OnboardingFlow / OnboardingStage)")
struct OnboardingFlowTests {
    /// Отдельный suite `UserDefaults` на каждый тест — иначе тесты видят настройки друг
    /// друга и настройки самой машины разработчика.
    private struct Storage {
        let preferences: AppPreferences
        let defaults: UserDefaults
        let suiteName: String

        init() {
            let suiteName = "app.kekoso.tests.onboarding.\(UUID().uuidString)"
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

    @Test("При обновлении с экрана триала 1.x остаётся только проверка хоткея")
    func oldTrialResumesAtShortcut() {
        let storage = Storage()
        defer { storage.cleanUp() }
        storage.defaults.set("trial", forKey: "onboardingStage")
        let flow = OnboardingFlow(preferences: storage.preferences)
        #expect(flow.stage == .shortcut)
        #expect(flow.stage.next == nil)
        flow.advance()
        #expect(storage.preferences.onboardingCompleted)
    }

    // MARK: - Порядок шагов

    @Test("пять шагов в объявленном порядке")
    func stagesAreInDeclaredOrder() {
        #expect(OnboardingStage.totalSteps == 5)
        #expect(OnboardingStage.allCases == [
            .welcome, .permissions, .microphone, .model, .shortcut
        ])
    }

    @Test("у первого шага нет предыдущего, у последнего — следующего")
    func edgesOfTheSequenceAreClosed() {
        #expect(OnboardingStage.welcome.previous == nil)
        #expect(OnboardingStage.shortcut.next == nil)
    }

    @Test("номера шагов идут с единицы")
    func stepNumbersStartAtOne() {
        #expect(OnboardingStage.welcome.stepNumber == 1)
        #expect(OnboardingStage.shortcut.stepNumber == 5)
    }

    // MARK: - Возобновляемость

    @Test("стадия сохраняется после КАЖДОГО перехода, а не в конце")
    func stageIsPersistedOnEveryStep() {
        let storage = Storage()
        defer { storage.cleanUp() }

        let flow = OnboardingFlow(preferences: storage.preferences)
        flow.advance()
        #expect(AppPreferences(defaults: storage.defaults).onboardingStage == .permissions)

        flow.advance()
        #expect(AppPreferences(defaults: storage.defaults).onboardingStage == .microphone)
    }

    @Test("падение на шаге модели возвращает на тот же шаг, а не в начало")
    func crashOnModelStepResumesThere() {
        let storage = Storage()
        defer { storage.cleanUp() }

        let flow = OnboardingFlow(preferences: storage.preferences)
        flow.advance()
        flow.advance()
        flow.advance()
        #expect(flow.stage == .model)

        // Новый запуск приложения — новая машина на том же хранилище.
        let afterRelaunch = OnboardingFlow(preferences: AppPreferences(defaults: storage.defaults))
        #expect(afterRelaunch.stage == .model, "иначе пользователь качает 483 МБ второй раз")
    }

    @Test("шаг назад тоже сохраняется")
    func goingBackIsPersisted() {
        let storage = Storage()
        defer { storage.cleanUp() }

        let flow = OnboardingFlow(preferences: storage.preferences)
        flow.advance()
        flow.advance()
        flow.goBack()

        #expect(flow.stage == .permissions)
        #expect(AppPreferences(defaults: storage.defaults).onboardingStage == .permissions)
    }

    @Test("на первом шаге кнопка назад ничего не ломает")
    func goingBackFromFirstStepIsSafe() {
        let storage = Storage()
        defer { storage.cleanUp() }

        let flow = OnboardingFlow(preferences: storage.preferences)
        flow.goBack()

        #expect(flow.stage == .welcome)
    }

    // MARK: - Завершение

    @Test("после последнего шага онбординг помечается пройденным")
    func advancingPastLastStepCompletes() {
        let storage = Storage()
        defer { storage.cleanUp() }

        let flow = OnboardingFlow(preferences: storage.preferences)
        for _ in 0..<(OnboardingStage.totalSteps - 1) {
            flow.advance()
        }
        #expect(flow.stage == .shortcut)
        #expect(!flow.isCompleted)

        flow.advance()
        #expect(flow.isCompleted)
        #expect(AppPreferences(defaults: storage.defaults).onboardingCompleted)
    }

    @Test("пройденный онбординг при следующем запуске не показывается")
    func completedOnboardingDoesNotReopen() {
        let storage = Storage()
        defer { storage.cleanUp() }

        let flow = OnboardingFlow(preferences: storage.preferences)
        flow.complete()

        let afterRelaunch = OnboardingFlow(preferences: AppPreferences(defaults: storage.defaults))
        #expect(afterRelaunch.isCompleted)
    }

    // MARK: - Переоткрытие из настроек

    @Test("переоткрытие возвращает на первый шаг и снимает флаг завершения")
    func restartGoesBackToTheFirstStep() {
        let storage = Storage()
        defer { storage.cleanUp() }

        let flow = OnboardingFlow(preferences: storage.preferences)
        flow.complete()
        flow.restart()

        #expect(flow.stage == .welcome)
        #expect(!flow.isCompleted)
        #expect(!AppPreferences(defaults: storage.defaults).onboardingCompleted)
    }

    @Test("переоткрытие не трогает настройки, которые к онбордингу не относятся")
    func restartLeavesUnrelatedSettingsAlone() {
        let storage = Storage()
        defer { storage.cleanUp() }

        var configured = storage.preferences
        configured.shortcuts = ShortcutBindings(bindings: [
            .toggleRecording: .modifier(keyCode: HotkeyKeyCode.function)
        ])

        let flow = OnboardingFlow(preferences: configured)
        flow.complete()
        flow.restart()

        let after = AppPreferences(defaults: storage.defaults)
        #expect(after.shortcuts.bindings[.toggleRecording] == .modifier(keyCode: HotkeyKeyCode.function))
    }

    // MARK: - Обвязка шага

    @Test("на первом экране нет ни полосы прогресса, ни стрелки возврата")
    func firstScreenHasNoChrome() {
        #expect(!OnboardingChrome.showsChrome(for: .welcome), "приветствие — обложка, а не шаг")
    }

    @Test("со второго шага обвязка есть на каждом")
    func everyLaterStepHasChrome() {
        let laterStages: [OnboardingStage] = [.permissions, .microphone, .model, .shortcut]

        #expect(laterStages.allSatisfy { OnboardingChrome.showsChrome(for: $0) })
    }

    // MARK: - Надпись на кнопке

    @Test("на последнем шаге кнопка обещает начало работы, а не конец настройки")
    func lastStepInvitesToStart() {
        let title = OnboardingCopy.advanceTitle(for: .shortcut)

        #expect(!title.contains("Finish"), "человек не заканчивает процедуру, а начинает пользоваться")
        #expect(title.contains("Start"))
    }

    @Test("на промежуточных шагах кнопка называется одинаково")
    func middleStepsShareOneTitle() {
        let titles = [OnboardingStage.welcome, .permissions, .microphone, .model]
            .map { OnboardingCopy.advanceTitle(for: $0) }

        #expect(Set(titles) == ["Continue"])
    }

    // MARK: - Прогресс

    @Test("прогресс-бар считает от единицы до полной шкалы")
    func progressSpansTheWholeFlow() {
        let storage = Storage()
        defer { storage.cleanUp() }

        let flow = OnboardingFlow(preferences: storage.preferences)
        #expect(flow.totalSteps == 5)
        #expect(abs(flow.progress - 1.0 / 5.0) < 0.0001)

        for _ in 0..<(OnboardingStage.totalSteps - 1) {
            flow.advance()
        }
        #expect(flow.progress == 1.0)
    }
}
