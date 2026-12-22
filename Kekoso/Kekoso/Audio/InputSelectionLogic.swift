//
//  InputSelectionLogic.swift
//  Kekoso
//

import Foundation

/// Дебаунс применения выбора устройства ввода (AC13). Само правило схлопывания живёт в общем
/// `DebounceWindow` — том же, на котором стоит `AudioDeviceWatcherLogic` рядом в
/// `AudioDeviceWatcher.swift`. Событие у них разное: тот дебaунсит уведомления HAL о смене
/// железа, этот — клики пользователя по списку устройств; общий у них механизм, а не значение,
/// поэтому здесь задаётся только длина окна.
nonisolated enum InputSelectionLogic {
    /// Окно дебаунса: серия выборов, пришедшая быстрее, чем поднимается захват (пользователь
    /// щёлкает по списку устройств), схлопывается в одно применение — в итоге применяется
    /// только последнее выбранное устройство, а не каждый промежуточный клик. Короче окна
    /// наблюдателя за устройствами: клик — намеренное действие человека, ждать его повтора
    /// дольше, чем нужно, значит тормозить отклик на собственное действие.
    static let window = DebounceWindow(interval: 0.3)

    static var debounceInterval: TimeInterval { window.interval }

    /// Нужно ли схлопнуть новый запрос выбора с уже запланированным применением, а не заводить
    /// для него отдельное срабатывание. См. `DebounceWindow.shouldCoalesce`.
    static func shouldCoalesce(elapsedSincePrevious elapsed: TimeInterval) -> Bool {
        window.shouldCoalesce(elapsedSincePrevious: elapsed)
    }
}
