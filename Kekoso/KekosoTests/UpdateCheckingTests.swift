//
//  UpdateCheckingTests.swift
//  KekosoTests
//

@testable import Kekoso
import Testing

/// Шпион вместо `NSApplication`: активационная политика — глобальное состояние процесса,
/// трогать её из тестов нельзя, а проверить последовательность вокруг окна обновления надо.
@MainActor
private final class EffectsSpy: UpdateActivationEffects {
    var hasOpenWindow: Bool
    private(set) var calls: [String] = []

    init(hasOpenWindow: Bool) {
        self.hasOpenWindow = hasOpenWindow
    }

    func setRegularPolicy() { calls.append("regular") }
    func setAccessoryPolicy() { calls.append("accessory") }
    func activateApp() { calls.append("activate") }
}

/// Фейковая реализация протокола — доказывает, что вокруг Sparkle можно построить дублёра,
/// то есть что потребители (меню-бар, Конфигурация) не завязаны на живой апдейтер.
@MainActor
private final class FakeUpdateChecker: UpdateChecking {
    var canCheckForUpdates = true
    var automaticallyChecksForUpdates = true
    var isUpdateSessionInProgress = false
    private(set) var checkCount = 0

    func checkForUpdates() {
        checkCount += 1
        canCheckForUpdates = false
    }
}

@Suite("Проверка обновлений")
@MainActor
struct UpdateCheckingTests {
    @Test("у приложения без открытых окон политика поднимается до .regular перед показом окна")
    func raisesPolicyWhenNoWindowOpen() {
        let spy = EffectsSpy(hasOpenWindow: false)
        let sequencer = UpdateActivationSequencer(effects: spy)

        sequencer.prepareForUpdateWindow()

        #expect(spy.calls == ["regular", "activate"])
    }

    @Test("при уже открытом окне политику второй раз не трогают, но приложение активируют")
    func doesNotRaisePolicyTwice() {
        let spy = EffectsSpy(hasOpenWindow: true)
        let sequencer = UpdateActivationSequencer(effects: spy)

        sequencer.prepareForUpdateWindow()

        #expect(spy.calls == ["activate"])
    }

    @Test("два подъёма подряд не поднимают политику дважды, но приложение выводят вперёд каждый раз")
    func preparingTwiceRaisesPolicyOnce() {
        // Так выглядит ручная проверка, нашедшая обновление: сначала политику поднимает
        // `checkForUpdates()`, затем Sparkle сообщает, что покажет найденное обновление.
        // Окно Sparkle через `AppState` не проходит, поэтому `hasOpenWindow` остаётся false.
        let spy = EffectsSpy(hasOpenWindow: false)
        let sequencer = UpdateActivationSequencer(effects: spy)

        sequencer.prepareForUpdateWindow()
        sequencer.prepareForUpdateWindow()

        #expect(spy.calls == ["regular", "activate", "activate"])
    }

    @Test("одного подъёма из фонового пути достаточно, чтобы политика вернулась после сессии")
    func backgroundOnlyPathRestoresPolicy() {
        // Фоновая проверка: `checkForUpdates()` никто не звал, единственный подъём приходит
        // из колбэка «сейчас покажу обновление».
        let spy = EffectsSpy(hasOpenWindow: false)
        let sequencer = UpdateActivationSequencer(effects: spy)

        sequencer.prepareForUpdateWindow()
        sequencer.finishUpdateSession()

        #expect(spy.calls == ["regular", "activate", "accessory"])
    }

    @Test("после закрытия окна обновления политика возвращается в .accessory")
    func restoresAccessoryAfterSession() {
        let spy = EffectsSpy(hasOpenWindow: false)
        let sequencer = UpdateActivationSequencer(effects: spy)
        sequencer.prepareForUpdateWindow()
        spy.hasOpenWindow = false

        sequencer.finishUpdateSession()

        #expect(spy.calls == ["regular", "activate", "accessory"])
    }

    @Test("иконка в Dock остаётся, если после закрытия окна обновления открыто другое окно")
    func keepsDockIconWhenAnotherWindowStaysOpen() {
        let spy = EffectsSpy(hasOpenWindow: false)
        let sequencer = UpdateActivationSequencer(effects: spy)
        sequencer.prepareForUpdateWindow()
        spy.hasOpenWindow = true

        sequencer.finishUpdateSession()

        #expect(spy.calls == ["regular", "activate"])
    }

    @Test("политика не возвращается в .accessory, если её не поднимали")
    func doesNotRestorePolicyItNeverRaised() {
        let spy = EffectsSpy(hasOpenWindow: true)
        let sequencer = UpdateActivationSequencer(effects: spy)
        sequencer.prepareForUpdateWindow()
        spy.hasOpenWindow = false

        sequencer.finishUpdateSession()

        #expect(spy.calls == ["activate"])
    }

    @Test("протокол подменяем целиком — потребителю хватает UpdateChecking")
    func protocolIsSubstitutable() {
        let fake = FakeUpdateChecker()
        let checker: any UpdateChecking = fake

        #expect(checker.canCheckForUpdates)
        checker.checkForUpdates()

        #expect(fake.checkCount == 1)
        #expect(!checker.canCheckForUpdates)
    }

    @Test("настройка автопроверки пишется через протокол, а не в обход него")
    func automaticChecksAreWritableThroughProtocol() {
        let fake = FakeUpdateChecker()
        let checker: any UpdateChecking = fake

        checker.automaticallyChecksForUpdates = false

        #expect(!fake.automaticallyChecksForUpdates)
    }
}
