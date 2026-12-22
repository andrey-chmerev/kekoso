//
//  ShortcutRecorderInputLogic.swift
//  Kekoso
//

import AppKit
import Foundation

/// Перевод одного физического события `NSEvent`-монитора рекордера в
/// `ShortcutRecorderLogic.RecorderInput` — чистая функция от примитивов (тип события, keyCode,
/// сырые флаги, номер кнопки мыши), а не от самого `NSEvent`.
///
/// Раньше это решение жило прямо во `ShortcutRecorderView` (`recorderInput(for:)`), вне тестов —
/// а решений в нём на самом деле четыре: какой `NSEvent.EventType` вообще что-то значит для
/// рекордера (`eventKind(for:)`, WARN из ревью тестов), перехват Esc и Backspace как отдельных
/// команд рекордера (а не кандидатов на `keyDown`), фиксация модификатора именно по отпусканию
/// (device-dependent бит стороны погас), и фильтр `flagsChanged` только по клавишам из
/// `HotkeyKeyCode.supported`. Инверсия любого из четырёх условий не ломает ни одного видимого
/// поведения вью напрямую — опечатка вроде `.otherMouseDown → .flagsChanged` в диспетчеризации
/// молча ломает приём кнопок мыши, и заметить это способен только живой `NSEvent` в
/// интеграционном сценарии, — поэтому конвенция проекта (чистая логика в
/// `nonisolated enum … Logic` рядом с грязным типом) здесь не стиль, а единственный способ
/// проверить эти четыре решения тестами. `ShortcutRecorderView` остаётся тонким: достаёт поля из
/// `NSEvent` (тип, keyCode, флаги, номер кнопки) и зовёт эту функцию.
///
/// `import AppKit` здесь — не нарушение «логика не подозревает об AppKit»: `NSEvent.EventType`
/// сам по себе замкнутый, бессостоятельный enum значений (в отличие от `NSEvent` — у того есть
/// окно, таймстамп и прочий живой контекст), тесты конструируют его случаи (`.otherMouseDown`)
/// напрямую, без единого живого события. Переводить его сперва в `UInt`, а внутри файла обратно
/// сверять с магическими числами (raw-значения `NSEventType*` из AppKit) было бы хуже: те же
/// самые константы, но без символических имён и без защиты компилятора от опечатки.
nonisolated enum ShortcutRecorderInputLogic {
    /// Подмножество типов `NSEvent`, способных родить `RecorderInput`. Монитор во
    /// `ShortcutRecorderView` слушает более широкую маску — она обязана включать `.keyUp`,
    /// иначе AppKit не считает событие «съеденным» до `keyDown`/`flagsChanged` того же
    /// нажатия, — но самостоятельного решения несут только эти три; `.keyUp` и всё остальное
    /// вью обязана свести к `nil` ещё до вызова этой функции.
    enum EventKind: Equatable {
        case keyDown
        case flagsChanged
        case otherMouseDown
    }

    /// Сужает широкую маску локального монитора (`.keyDown`, `.keyUp`, `.flagsChanged`,
    /// `.otherMouseDown` — вью обязана слушать все четыре) до `EventKind`, на котором эта логика
    /// вообще принимает решения. `nil` — тип не несёт для рекордера ни одного решения (включая
    /// `.keyUp`, который нужен только AppKit'у, чтобы считать нажатие «съеденным» целиком).
    static func eventKind(for type: NSEvent.EventType) -> EventKind? {
        switch type {
        case .keyDown: return .keyDown
        case .flagsChanged: return .flagsChanged
        case .otherMouseDown: return .otherMouseDown
        default: return nil
        }
    }

    /// Backspace/Delete — снимает текущее назначение слота. Отдельная константа: `HotkeyKeyCode`
    /// не заводит её, это не клавиша хоткея, а команда рекордера.
    static let deleteKeyCode = 0x33

    /// Разбирает одно событие в `RecorderInput`. `nil` — событие не несёт решения (например,
    /// `flagsChanged` неподдерживаемой клавиши, или взведённый, а не снятый, бит стороны).
    static func recorderInput(
        for kind: EventKind,
        keyCode: Int,
        rawFlags: UInt64,
        mouseButton: Int
    ) -> ShortcutRecorderLogic.RecorderInput? {
        switch kind {
        case .keyDown:
            if keyCode == HotkeyKeyCode.escape { return .escape }
            if keyCode == deleteKeyCode { return .clear }
            return .keyDown(keyCode: keyCode, modifiers: rawFlags)

        case .flagsChanged:
            // Модификатор фиксируется по отпусканию: нажатие само по себе не решает ничего —
            // ждём, пока device-dependent бит стороны погаснет для того самого keyCode, на
            // который пришло событие.
            guard HotkeyKeyCode.supported.contains(keyCode) else { return nil }
            guard !HotkeyKeyCode.isPressed(keyCode: keyCode, rawFlags: rawFlags) else { return nil }
            return .modifierReleased(keyCode: keyCode)

        case .otherMouseDown:
            // Левая и правая кнопка сюда не долетают вовсе — у них свои типы события
            // (`.leftMouseDown`/`.rightMouseDown`), которые монитор не слушает: назначить старт
            // диктовки на левый клик значило бы отобрать у человека мышь целиком.
            return .mouseDown(button: mouseButton)
        }
    }
}
