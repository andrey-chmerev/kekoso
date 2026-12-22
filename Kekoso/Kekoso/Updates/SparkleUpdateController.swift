//
//  SparkleUpdateController.swift
//  Kekoso
//

import AppKit
import Sparkle

/// Настоящие эффекты вокруг окна обновления — единственное место, где трогается
/// активационная политика процесса ради Sparkle.
@MainActor
final class AppKitUpdateActivationEffects: UpdateActivationEffects {
    private let openWindowCheck: @MainActor () -> Bool

    /// - Parameter openWindowCheck: спрашивает у `AppState`, открыто ли хотя бы одно окно.
    ///   Замыканием, а не ссылкой на `AppState`, чтобы апдейтер не тянул за собой состояние
    ///   приложения ради одного булева значения.
    init(openWindowCheck: @escaping @MainActor () -> Bool) {
        self.openWindowCheck = openWindowCheck
    }

    var hasOpenWindow: Bool { openWindowCheck() }

    func setRegularPolicy() {
        NSApp.setActivationPolicy(.regular)
    }

    func setAccessoryPolicy() {
        NSApp.setActivationPolicy(.accessory)
    }

    func activateApp() {
        NSApp.activate()
    }
}

/// Приёмник обратных вызовов пользовательского драйвера Sparkle.
///
/// Отдельным объектом, а не конформансом самого контроллера: `SPUStandardUpdaterController`
/// принимает делегата только в инициализаторе, а передать туда ещё не построенный `self`
/// нельзя.
@MainActor
private final class UpdateSessionObserver: NSObject, SPUStandardUserDriverDelegate {
    var onWillShowUpdate: (() -> Void)?
    var onSessionWillFinish: (() -> Void)?

    /// Sparkle вот-вот покажет окно найденного обновления — в том числе найденного
    /// **фоновой** проверкой, для которой другого сигнала нет. Ручной путь поднимает
    /// политику сам (`checkForUpdates()`), потому что там показать надо и «обновлений
    /// нет», а до этого колбэка такой случай не доходит.
    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        onWillShowUpdate?()
    }

    func standardUserDriverWillFinishUpdateSession() {
        onSessionWillFinish?()
    }
}

/// Реализация `UpdateChecking` поверх Sparkle — единственный файл приложения, который знает
/// про существование этой библиотеки (R8).
///
/// Расписание фоновых проверок ведёт сам Sparkle: `SUEnableAutomaticChecks` в `Info.plist`
/// плюс `startingUpdater: true` здесь. Ручного `checkForUpdatesInBackground()` в коде нет
/// намеренно — он ломает собственный интервал апдейтера и его же phased rollout.
@MainActor
final class SparkleUpdateController: UpdateChecking {
    private let updaterController: SPUStandardUpdaterController
    private let sequencer: UpdateActivationSequencer
    private let observer: UpdateSessionObserver

    /// - Parameter openWindowCheck: открыто ли хотя бы одно окно приложения (`AppState`).
    init(openWindowCheck: @escaping @MainActor () -> Bool) {
        let observer = UpdateSessionObserver()
        self.observer = observer
        sequencer = UpdateActivationSequencer(
            effects: AppKitUpdateActivationEffects(openWindowCheck: openWindowCheck)
        )
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: observer
        )
        observer.onWillShowUpdate = { [weak self] in
            // Фоновая проверка нашла обновление. Без подъёма политики окно у приложения
            // с `LSUIElement` не выйдет вперёд и не получит фокус (R7, AC3), а это самый
            // частый путь во всей фиче — ручную проверку человек запускает редко.
            //
            // Здесь приложение выводится вперёд и на фоновом пути — так написан AC3
            // («окно выходит на передний план и получает фокус»), без оговорок про то,
            // кто инициировал проверку. У Sparkle на этот счёт своё мнение: для фонового
            // приложения он показал бы алерт позади других окон, когда система занята
            // (см. `standardUserDriverShouldHandleShowingScheduledUpdate:andInImmediateFocus:`).
            // Если ежедневная проверка окажется навязчивой, правка ровно одна: звать здесь
            // подъём политики без активации, оставив вывод вперёд ручному пути. Решать это
            // надо на живой сборке — пункт 1.7 в field-checks.md.
            self?.sequencer.prepareForUpdateWindow()
        }
        observer.onSessionWillFinish = { [weak self] in
            self?.sequencer.finishUpdateSession()
        }
    }

    var isUpdateSessionInProgress: Bool {
        sequencer.isSessionInProgress
    }

    var canCheckForUpdates: Bool {
        updaterController.updater.canCheckForUpdates
    }

    var automaticallyChecksForUpdates: Bool {
        get { updaterController.updater.automaticallyChecksForUpdates }
        set { updaterController.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() {
        // Ручная проверка показывает окно в любом исходе — в том числе «обновлений нет»,
        // до которого `standardUserDriverWillHandleShowingUpdate` не доходит. Повторный
        // вызов из того колбэка безопасен: политика уже поднята, и `needsRegularPolicy`
        // вернёт `false`.
        sequencer.prepareForUpdateWindow()
        updaterController.updater.checkForUpdates()
    }
}
