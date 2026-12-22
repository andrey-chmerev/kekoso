//
//  AppEnvironmentRecordingControlTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Остановка записи снаружи панели (R10, R11, AC13, AC15) и уведомление о нештатном там, где
/// панели на экране нет (R6, AC8, AC9).
@MainActor
@Suite("Сборка приложения (AppEnvironment) — остановка записи и уведомления")
struct AppEnvironmentRecordingControlTests {
    /// AC14: пункт меню-бара неактивен, пока записи нет, но вызов всё равно обязан быть
    /// безвредным — меню собирается заново при каждом открытии, и гонка «нажали ровно в момент
    /// окончания записи» реальна.
    @Test("остановка без идущей записи ничего не делает и не роняет приложение")
    func stoppingWithoutARecordingIsHarmless() async {
        let appState = AppState()
        let environment = AppEnvironment(appState: appState)

        await environment.stopRecording()

        #expect(appState.recordingState == .idle)
    }

    /// R11, AC15: это и есть починка бага «кнопки Stop/Cancel ничего не делают». Стенд
    /// `Rig` даёт живой координатор на моках, а `bindPanelControls` — ровно та связка, что
    /// пропадала: без неё замыкания панели оставались `nil`, и кнопки на экране молчали.
    @Test("кнопка Stop панели доводит запись до вставки текста")
    func panelStopButtonFinishesTheRecording() async {
        let rig = Rig()
        rig.engine.transcriptToReturn = Transcript(text: "привет из панели")
        let environment = AppEnvironment(appState: AppState())
        environment.bindPanelControls(to: rig.coordinator)

        await rig.coordinator.beginRecording()
        environment.panel.model.onStop?()

        for _ in 0..<200 where rig.delivery.deliveredText == nil {
            await Task.yield()
        }

        #expect(rig.delivery.deliveredText == "привет из панели")
        #expect(rig.log.entries.contains("history.append"))
    }

    /// Cancel — не «то же самое, только тише»: он обязан оборвать запись без распознавания,
    /// без истории и без вставки. Проверяется именно это различие, иначе одинаково зелёным
    /// был бы и код, в котором обе кнопки делают одно и то же.
    @Test("кнопка Cancel панели обрывает запись без вставки и без истории")
    func panelCancelButtonAbortsTheRecording() async {
        let rig = Rig()
        rig.engine.transcriptToReturn = Transcript(text: "этот текст не должен появиться")
        let environment = AppEnvironment(appState: AppState())
        environment.bindPanelControls(to: rig.coordinator)

        await rig.coordinator.beginRecording()
        environment.panel.model.onCancel?()

        for _ in 0..<50 {
            await Task.yield()
        }

        #expect(rig.delivery.deliveredText == nil)
        #expect(!rig.log.entries.contains("history.append"))
        #expect(rig.log.entries.contains("capture.cancel"))
    }

    /// Обе кнопки обязаны быть подключены — незаполненное замыкание и есть тот самый баг,
    /// который эта задача чинит.
    @Test("после сборки конвейера обе кнопки панели подключены")
    func bothPanelButtonsAreWired() {
        let rig = Rig()
        let environment = AppEnvironment(appState: AppState())

        #expect(environment.panel.model.onStop == nil)
        #expect(environment.panel.model.onCancel == nil)

        environment.bindPanelControls(to: rig.coordinator)

        #expect(environment.panel.model.onStop != nil)
        #expect(environment.panel.model.onCancel != nil)
    }

    /// В синтетическом прогоне конвейер не поднят вовсе (DEC-012), и остановка обязана
    /// деградировать молча, а не пытаться дотянуться до несуществующего координатора и не
    /// подменять состояние своими руками: фазу переключает конвейер, а не пункт меню.
    @Test("остановка при не поднятом конвейере не трогает состояние приложения")
    func stoppingWithoutACoordinatorLeavesStateAlone() async {
        let appState = AppState()
        appState.recordingState = .recording
        let environment = AppEnvironment(appState: appState)

        await environment.stopRecording()

        #expect(environment.coordinator == nil)
        #expect(appState.recordingState == .recording, "состояние меняет конвейер, а не вызов снаружи")
    }

    // MARK: - REV-4: глушение хоткеев на время записи нового сочетания

    /// `AppEnvironment.hotkey` — конкретный `EventTapHotkeyMonitor`, а не протокол `HotkeyMonitor`
    /// (`AppEnvironment.swift:125`), и `init` его не инжектирует, в отличие от `capture`/`engine`.
    /// Подставить `MockHotkeyMonitor` из `DictationCoordinatorTestSupport.swift` в `AppEnvironment`
    /// поэтому негде без изменения сборки приложения — а это вне рамок находки REV-4 (правит
    /// один файл, `AppEnvironment+License.swift`, параллельно с другими фиксерами). Мок при этом
    /// всё равно почищен (см. `MockHotkeyMonitor.configure`) — он размечен под `DictationCoordinator`,
    /// который тоже реализует `HotkeyMonitor`, и годится для будущих тестов на этом пути.
    ///
    /// Вместо мока здесь проверяется реальный эффект на настоящем `EventTapHotkeyMonitor`: тап
    /// в тестах не поднимается (`start()` не зовётся, живого `CGEventTap` нет), а действующий
    /// набор монитор отдаёт наружу для чтения — `private(set)`, менять его можно только через
    /// `configure(bindings:)`.
    private func currentHotkeyBindings(of environment: AppEnvironment) -> ShortcutBindings {
        environment.hotkey.bindings
    }

    /// `AppEnvironment` всегда строит `AppPreferences()` поверх `.standard` (тот же случай, что
    /// у `AppEnvironmentTests.withRestoredInputDeviceUID`) — тест обязан вернуть исходные
    /// назначения, иначе засорит настройки разработчика и соседние тесты/прогоны.
    private func withRestoredShortcutBindings<T>(_ body: () throws -> T) rethrows -> T {
        let key = "shortcutBindings"
        let original = UserDefaults.standard.data(forKey: key)
        defer {
            if let original {
                UserDefaults.standard.set(original, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        return try body()
    }

    /// AC (REV-4): пока в настройках идёт запись нового сочетания, глобальные хоткеи заглушены
    /// пустым набором — иначе назначение нового сочетания начиналось бы диктовкой прямо поверх
    /// окна настроек (см. doc-комментарий `setShortcutRecording`).
    @Test("запись нового сочетания глушит глобальные хоткеи пустым набором")
    func startingShortcutRecordingMutesGlobalHotkeys() throws {
        let environment = AppEnvironment(appState: AppState())

        environment.setShortcutRecording(true)

        #expect(currentHotkeyBindings(of: environment) == ShortcutBindings(bindings: [:]))
    }

    /// Проверяется именно нестандартный набор из настроек, а не `.default` — иначе тест прошёл
    /// бы и на коде, захардкодившем дефолт вместо чтения `AppPreferences().shortcuts`.
    @Test("завершение записи сочетания возвращает набор из настроек, а не дефолт")
    func endingShortcutRecordingRestoresConfiguredBindings() throws {
        try withRestoredShortcutBindings {
            let custom = ShortcutBindings(bindings: [
                .pushToTalk: .mouseButton(number: 3)
            ])
            #expect(custom != .default, "случай обязан отличаться от дефолта, иначе не показателен")
            let data = try #require(try? JSONEncoder().encode(custom))
            UserDefaults.standard.set(data, forKey: "shortcutBindings")

            let environment = AppEnvironment(appState: AppState())

            environment.setShortcutRecording(false)

            #expect(currentHotkeyBindings(of: environment) == custom)
        }
    }

    // MARK: - REV-15: таймер-страховка глушения

    /// «Штатное завершение» — `setShortcutRecording(false)`, ровно то, что зовёт
    /// `ConfigurationView` по `.onChange`/`.onDisappear`. Таймер обязан быть снят, а не просто
    /// забыт: живой, но никем не читаемый `Timer` продолжал бы стрелять по расписанию.
    @Test("штатное завершение записи сочетания снимает таймер-страховку")
    func endingShortcutRecordingDismantlesTheSafetyTimer() throws {
        let environment = AppEnvironment(appState: AppState())

        environment.setShortcutRecording(true)
        let armedTimer = try #require(environment.shortcutRecordingSafetyTimer)
        #expect(armedTimer.isValid == true)

        environment.setShortcutRecording(false)

        #expect(environment.shortcutRecordingSafetyTimer == nil)
        #expect(armedTimer.isValid == false, "снятый таймер не должен остаться тикать в фоне")
    }

    /// Повторный вход в запись (щелчок по другой строке рекордера без завершения первой) не
    /// должен копить второй таймер поверх первого — тогда более ранний срабатывал бы раньше,
    /// чем истечёт время, отведённое второй попытке.
    @Test("повторная запись сочетания переустанавливает таймер, а не плодит второй")
    func startingShortcutRecordingAgainReplacesRatherThanDuplicatesTheTimer() throws {
        let environment = AppEnvironment(appState: AppState())

        environment.setShortcutRecording(true)
        let firstTimer = try #require(environment.shortcutRecordingSafetyTimer)

        environment.setShortcutRecording(true)
        let secondTimer = try #require(environment.shortcutRecordingSafetyTimer)

        #expect(firstTimer.isValid == false, "первый таймер обязан быть снят до установки второго")
        #expect(secondTimer.isValid == true)
    }

    /// Мутационная проверка находки: если бы `setShortcutRecording` не заводил страховку (или
    /// заводил её, но никогда не срабатывал), этот тест бы не увидел восстановленных сочетаний —
    /// `.fire()` симулирует истечение `shortcutRecordingSafetyInterval` без реального ожидания.
    ///
    /// Не через `withRestoredShortcutBindings`: тот синхронный, а срабатывание таймера уходит в
    /// `Task { @MainActor in … }` (см. doc-комментарий `setShortcutRecording`) — ждать его
    /// завершения нужно до восстановления `UserDefaults`, иначе `defer` синхронного хелпера
    /// откатил бы настройки раньше, чем таймер успел бы их прочитать.
    @Test("срабатывание таймера-страховки само возвращает сочетания из настроек")
    func safetyTimerFiringRestoresConfiguredBindings() async throws {
        let key = "shortcutBindings"
        let original = UserDefaults.standard.data(forKey: key)
        defer {
            if let original {
                UserDefaults.standard.set(original, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        let custom = ShortcutBindings(bindings: [
            .toggleRecording: .modifier(keyCode: HotkeyKeyCode.rightCommand)
        ])
        let data = try #require(try? JSONEncoder().encode(custom))
        UserDefaults.standard.set(data, forKey: key)

        let environment = AppEnvironment(appState: AppState())
        environment.setShortcutRecording(true)
        #expect(currentHotkeyBindings(of: environment) == ShortcutBindings(bindings: [:]))

        let timer = try #require(environment.shortcutRecordingSafetyTimer)
        timer.fire()

        for _ in 0..<200 where currentHotkeyBindings(of: environment) != custom {
            await Task.yield()
        }

        #expect(currentHotkeyBindings(of: environment) == custom)
        #expect(environment.shortcutRecordingSafetyTimer == nil, "срабатывание обязано снять сам таймер")
    }

    /// Пара «начать → закончить» обязана вернуть монитор ровно в исходное состояние — не в
    /// дефолт и не в пустоту, а в тот набор, что был до глушения.
    @Test("после пары «начать → закончить» запись сочетания монитор возвращается к исходному")
    func shortcutRecordingRoundTripRestoresOriginalState() throws {
        try withRestoredShortcutBindings {
            let custom = ShortcutBindings(bindings: [
                .cancelRecording: .modifier(keyCode: HotkeyKeyCode.leftCommand)
            ])
            let data = try #require(try? JSONEncoder().encode(custom))
            UserDefaults.standard.set(data, forKey: "shortcutBindings")

            let environment = AppEnvironment(appState: AppState())
            let before = currentHotkeyBindings(of: environment)

            environment.setShortcutRecording(true)
            environment.setShortcutRecording(false)

            #expect(currentHotkeyBindings(of: environment) == before)
        }
    }
}
