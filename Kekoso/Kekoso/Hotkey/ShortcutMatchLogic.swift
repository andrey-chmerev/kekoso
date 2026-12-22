//
//  ShortcutMatchLogic.swift
//  Kekoso
//

import Foundation

/// Чистое сопоставление события тапа с назначенным действием — без `CGEvent` в сигнатуре.
///
/// `EventTapHotkeyMonitor.handle(type:event:)` разбирает `CGEvent` на примитивы (keyCode,
/// сырые флаги, вниз/вверх, авто-повтор) и передаёт их сюда; здесь и только здесь решается,
/// какому `ShortcutAction` из `ShortcutBindings` соответствует событие, если вообще
/// соответствует. Вынос в `nonisolated enum` без побочных эффектов — тот же приём, что у
/// остальных `…Logic`-типов слоя: решение проверяется тестами без живого `CGEventTap` и без
/// Accessibility-разрешения.
nonisolated enum ShortcutMatchLogic {
    /// Результат совпадения: какое действие и в какую сторону (нажато/отпущено).
    struct Match: Equatable {
        let action: ShortcutAction
        let isPressed: Bool
    }

    /// Сопоставляет клавиатурное событие (`flagsChanged` для одиночного модификатора,
    /// `keyDown`/`keyUp` для комбинации) с назначенным действием.
    ///
    /// - Parameters:
    ///   - bindings: текущие назначения.
    ///   - keyCode: keyCode события.
    ///   - rawFlags: сырые биты `CGEventFlags` события.
    ///   - isDown: `keyDown` (`true`) или `keyUp` (`false`) — используется только веткой
    ///     `.combination`. У `.modifier` направление читается из device-dependent бита в
    ///     `rawFlags` (`HotkeyKeyCode.isPressed`), потому что `flagsChanged` физически не
    ///     несёт «вниз/вверх» — это одно и то же событие что на нажатии, что на отпускании,
    ///     различить их можно только по состоянию бита (Pitfall #11 research.md).
    ///   - isAutorepeat: `CGEventField.keyboardEventAutorepeat` события.
    /// - Returns: совпадение или `nil`, если событие не относится ни к одному назначению.
    ///
    /// Авто-повтор отбрасывается здесь и немедленно, до машины состояний (Pitfall #10
    /// research.md): обычная клавиша шлёт `keyDown` раз в 1/30 c, пока её держат, а toggle
    /// трактует каждый `keyDown` как переключение состояния — без фильтра удержание
    /// назначенной комбинации остановило бы запись само, ещё до отпускания клавиши.
    /// Модификаторы этой проблемы не имеют (`flagsChanged` не повторяется), поэтому фильтр
    /// безопасно применить до разбора на ветки, не проверяя их отдельно.
    static func match(
        bindings: ShortcutBindings,
        keyCode: Int,
        rawFlags: UInt64,
        isDown: Bool,
        isAutorepeat: Bool
    ) -> Match? {
        guard !isAutorepeat else { return nil }

        // Порядок `ShortcutAction.allCases`, а не порядок обхода словаря `bindings`: набор
        // с дублем не должен возникать по построению настроек, но если он всё же возникнет,
        // результат обязан быть детерминированным, а не зависеть от хеширования ключей
        // словаря, которое может отличаться между запусками.
        for action in bindings.actions {
            guard let trigger = bindings.bindings[action] else { continue }
            switch trigger {
            case .modifier(let boundKeyCode):
                guard boundKeyCode == keyCode else { continue }
                let isPressed = HotkeyKeyCode.isPressed(keyCode: keyCode, rawFlags: rawFlags)
                return Match(action: action, isPressed: isPressed)

            case .combination(let boundKeyCode, let boundModifiers):
                guard boundKeyCode == keyCode else { continue }
                // Сравнение на точное равенство после маскирования, а не «содержит все
                // назначенные биты»: иначе назначенный ⌥Space совпал бы и с голым ⌘⌥Space —
                // лишний зажатый модификатор обязан считаться другим сочетанием, а не
                // расширением этого.
                let significant = ShortcutModifiers.significant
                guard rawFlags & significant == boundModifiers & significant else { continue }
                return Match(action: action, isPressed: isDown)

            case .mouseButton:
                continue
            }
        }
        return nil
    }

    /// Сопоставляет мышиное событие (`otherMouseDown`/`otherMouseUp`) с назначенным действием.
    ///
    /// Кнопки 0 (левая) и 1 (правая) отсекаются безусловно, ещё до обращения к `bindings`:
    /// назначить старт диктовки на левый или правый клик значит отобрать у человека мышь
    /// целиком, и это не должно совпасть даже в теории — если такое значение каким-то путём
    /// окажется в сохранённых настройках (баг миграции, ручное редактирование файла), матчинг
    /// обязан молчать, а не активировать действие.
    static func matchMouse(
        bindings: ShortcutBindings,
        buttonNumber: Int,
        isDown: Bool
    ) -> Match? {
        guard buttonNumber >= 2 else { return nil }

        // Тот же принцип детерминированного порядка, что и в `match(bindings:keyCode:…)`.
        for action in bindings.actions {
            guard case .mouseButton(let boundNumber) = bindings.bindings[action] else { continue }
            guard boundNumber == buttonNumber else { continue }
            return Match(action: action, isPressed: isDown)
        }
        return nil
    }
}
