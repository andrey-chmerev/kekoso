//
//  UpdateChecking.swift
//  Kekoso
//

import Foundation

/// Единственная точка, через которую приложение говорит с апдейтером (R8).
///
/// Тот же приём, что у `ASREngine` и `TextDelivery`: потребители — пункт меню-бара и раздел
/// Конфигурации — знают про обновления ровно столько, сколько описано здесь, и не знают ни
/// про Sparkle, ни про то, что апдейтер вообще может отсутствовать (`AppEnvironment` отдаёт
/// его опциональным).
@MainActor
protocol UpdateChecking: AnyObject {
    /// Можно ли начать проверку прямо сейчас. Ложно, пока идёт предыдущая проверка или
    /// установка, — на этом строится задизейбленный пункт меню (R5).
    var canCheckForUpdates: Bool { get }

    /// Проверять ли обновления автоматически. Читается и пишется прямо у апдейтера: второй
    /// копии этой настройки в `AppPreferences` нет намеренно, иначе два источника правды
    /// разъезжаются при первом же обновлении, поставленном мимо переключателя (R6).
    var automaticallyChecksForUpdates: Bool { get set }

    /// Проверка по требованию человека: показывает окно с результатом в любом случае —
    /// и когда обновление есть, и когда его нет.
    func checkForUpdates()

    /// Идёт ли сессия обновления прямо сейчас — то есть показано ли окно Sparkle.
    ///
    /// Спрашивает не апдейтер о себе, а оболочка: окно Sparkle не проходит через
    /// `AppState.windowOpened`, поэтому закрытие последнего окна Kekoso во время сессии
    /// возвращало процесс в `.accessory` — и Dock гас прямо под открытым окном обновления.
    var isUpdateSessionInProgress: Bool { get }
}

/// Побочные эффекты AppKit вокруг окна обновления — за протоколом, чтобы последовательность
/// «поднять политику → активировать → вернуть политику» проверялась тестом.
///
/// Активационная политика — глобальное состояние процесса: тест, который дёргает её
/// по-настоящему, ломает соседние тесты и сам зависит от порядка запуска.
@MainActor
protocol UpdateActivationEffects: AnyObject {
    /// Открыто ли сейчас хотя бы одно окно приложения.
    var hasOpenWindow: Bool { get }
    func setRegularPolicy()
    func setAccessoryPolicy()
    func activateApp()
}

/// Приводит приложение в состояние, в котором окно Sparkle видно человеку, и возвращает всё
/// обратно, когда сессия обновления закончилась (R7, AC3).
///
/// Kekoso живёт как `.accessory` (`LSUIElement`), а у такого приложения показанное окно не
/// выходит на передний план и не получает фокус. Решения «поднимать ли» и «возвращать ли»
/// приняты в `UpdatePolicyLogic`; здесь только их исполнение и одна память: политику
/// возвращаем, лишь если сами её поднимали, — иначе приложение, открытое пользователем в
/// Dock ещё до проверки, потеряет иконку не по своей вине.
@MainActor
final class UpdateActivationSequencer {
    private let effects: UpdateActivationEffects
    private var raisedPolicy = false

    init(effects: UpdateActivationEffects) {
        self.effects = effects
    }

    /// Вызывается перед тем, как Sparkle покажет окно.
    ///
    /// Идемпотентен по подъёму политики: на одну сессию обновления вызовов бывает два —
    /// ручная проверка поднимает политику заранее (ей надо показать и «обновлений нет»),
    /// а потом Sparkle сообщает, что покажет найденное обновление. Окно Sparkle не
    /// проходит через `AppState.windowOpened`, поэтому `hasOpenWindow` ко второму вызову
    /// не меняется — без памяти о собственном подъёме условие сработало бы дважды.
    /// Приложение вперёд выводим каждый раз: окно вот-вот появится, и это ровно тот
    /// момент, когда его надо показать человеку.
    func prepareForUpdateWindow() {
        if !raisedPolicy, UpdatePolicyLogic.needsRegularPolicy(hasOpenWindow: effects.hasOpenWindow) {
            effects.setRegularPolicy()
            raisedPolicy = true
        }
        effects.activateApp()
    }

    /// Идёт ли сессия обновления — ровно то же состояние, которым секвенсер помнит собственный
    /// подъём политики. Отдельного флага рядом нет намеренно: два признака одного и того же
    /// разъезжаются на первой же нештатной последовательности вызовов.
    var isSessionInProgress: Bool { raisedPolicy }

    /// Вызывается, когда Sparkle закончил сессию обновления и его окна закрыты.
    func finishUpdateSession() {
        guard raisedPolicy else { return }
        guard UpdatePolicyLogic.shouldRestoreAccessory(hasOpenWindow: effects.hasOpenWindow) else { return }
        effects.setAccessoryPolicy()
        raisedPolicy = false
    }
}
