//
//  KeycapView.swift
//  Kekoso
//

import SwiftUI

/// Как показать клавишу человеку.
///
/// Словами «right Command» клавишу приходится искать переводом: сначала прочитать, потом
/// сопоставить с тем, что нарисовано на самой клавиатуре. На кнопке написано `⌘`, и именно
/// этот символ человек находит глазами за долю секунды. Поэтому клавиша показывается так же,
/// как выглядит: символ плюс сторона.
///
/// Разделение на `side` и `glyph` не косметическое: «Right» — это уточнение, которого на
/// физической клавише нет, и оно должно читаться как подпись, а не как часть символа.
nonisolated enum KeycapLogic {
    /// Символ клавиши — то, что на ней написано.
    ///
    /// Таблицей, а не `switch`: клавиш девять, и разветвление на девять веток swiftlint
    /// справедливо считает слишком сложным для функции, вся работа которой — соответствие
    /// «клавиша → надпись».
    private static let glyphs: [Int: String] = [
        HotkeyKeyCode.rightCommand: "⌘",
        HotkeyKeyCode.leftCommand: "⌘",
        HotkeyKeyCode.rightShift: "⇧",
        HotkeyKeyCode.leftShift: "⇧",
        HotkeyKeyCode.rightOption: "⌥",
        HotkeyKeyCode.leftOption: "⌥",
        HotkeyKeyCode.rightControl: "⌃",
        HotkeyKeyCode.leftControl: "⌃",
        HotkeyKeyCode.function: "fn",
        HotkeyKeyCode.escape: "esc"
    ]

    /// Клавиши, у которых есть парная на другой стороне клавиатуры, и подпись стороны.
    ///
    /// `var`, а не `let`: подписи переведены на язык интерфейса, а он меняется без
    /// перезапуска — сохранённый один раз словарь застрял бы на языке первого обращения.
    private static var sides: [Int: String] {
        [
            HotkeyKeyCode.rightCommand: Localized.text("Right"),
            HotkeyKeyCode.leftCommand: Localized.text("Left"),
            HotkeyKeyCode.rightShift: Localized.text("Right"),
            HotkeyKeyCode.leftShift: Localized.text("Left"),
            HotkeyKeyCode.rightOption: Localized.text("Right"),
            HotkeyKeyCode.leftOption: Localized.text("Left"),
            HotkeyKeyCode.rightControl: Localized.text("Right"),
            HotkeyKeyCode.leftControl: Localized.text("Left")
        ]
    }

    static func glyph(forKeyCode keyCode: Int) -> String {
        glyphs[keyCode] ?? "?"
    }

    /// Сторона клавиатуры, если клавиш с таким символом две. `nil` — уточнять нечего.
    ///
    /// Уточнение обязательно для каждого парного модификатора, а не только для ⌘: символ
    /// `⇧` без стороны описывает сразу две физические клавиши, и человек, назначивший правый
    /// Shift, увидел бы подсказку, указывающую в том числе на левый.
    static func side(forKeyCode keyCode: Int) -> String? {
        sides[keyCode]
    }

    /// Символы модификаторов и порядок их показа берутся у модели сочетания
    /// (`ShortcutModifiers.symbolsInDisplayOrder`): это тот же набор битов, которым сочетание
    /// хранится и сравнивается, и держать здесь вторую его копию значило бы завести таблицу,
    /// которая однажды молча разойдётся с первой.
    private static var modifierGlyphOrder: [(mask: UInt64, symbol: String)] {
        ShortcutModifiers.symbolsInDisplayOrder
    }

    /// Клавиши, чья надпись одинакова на любом языке: буквы, цифры, пунктуация, стрелки,
    /// F-ряд и цифровой блок.
    ///
    /// Раскладка — ANSI US по позиции keycode, а не текущая раскладка пользователя: сопоставить
    /// keycode с активной раскладкой означало бы завести маппинг вида Clipy/Sauce, а это
    /// исследование намеренно отложило отдельной задачей (см. research.md). Следствие —
    /// осознанный компромисс, а не недосмотр: на кириллической раскладке подпись покажет
    /// букву ANSI-позиции, а не то, что физически напечатано на колпачке клавиши.
    ///
    /// Пунктуация и F-ряд появились здесь не для полноты справочника: рекордер принимает
    /// **любую** обычную клавишу (`ShortcutRecorderLogic.RecorderInput.keyDown` не сверяется
    /// ни с каким списком), и всё, чего нет в таблице, человек видел подписью `Key` — то есть
    /// назначенное им сочетание переставало читаться. Полем 2026-09-01 так выглядел ⌘\:
    /// в настройках `⌘ Key`.
    ///
    /// Цифровой блок отделён приставкой `Num`, а не показан голой цифрой: `1` на основном ряду
    /// и `1` на блоке — две разные физические клавиши с разными keycode, и одинаковая подпись
    /// означала бы, что человек не может отличить назначенное от того, что он нажимает.
    static let untranslatedKeyNames: [Int: String] = [
        0x30: "Tab",
        0x7E: "↑", 0x7D: "↓", 0x7B: "←", 0x7C: "→",
        0x00: "A", 0x0B: "B", 0x08: "C", 0x02: "D", 0x0E: "E", 0x03: "F", 0x05: "G", 0x04: "H",
        0x22: "I", 0x26: "J", 0x28: "K", 0x25: "L", 0x2E: "M", 0x2D: "N", 0x1F: "O", 0x23: "P",
        0x0C: "Q", 0x0F: "R", 0x01: "S", 0x11: "T", 0x20: "U", 0x09: "V", 0x0D: "W", 0x07: "X",
        0x10: "Y", 0x06: "Z",
        0x1D: "0", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5", 0x16: "6", 0x1A: "7",
        0x1C: "8", 0x19: "9",
        0x32: "`", 0x1B: "-", 0x18: "=", 0x21: "[", 0x1E: "]", 0x2A: "\\",
        0x29: ";", 0x27: "'", 0x2B: ",", 0x2F: ".", 0x2C: "/",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
        0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
        0x69: "F13", 0x6B: "F14", 0x71: "F15", 0x6A: "F16", 0x40: "F17", 0x4F: "F18",
        0x50: "F19", 0x5A: "F20",
        0x52: "Num 0", 0x53: "Num 1", 0x54: "Num 2", 0x55: "Num 3", 0x56: "Num 4",
        0x57: "Num 5", 0x58: "Num 6", 0x59: "Num 7", 0x5B: "Num 8", 0x5C: "Num 9",
        0x41: "Num .", 0x43: "Num *", 0x45: "Num +", 0x4B: "Num /", 0x4E: "Num −",
        0x51: "Num =",
        // Слова, а не переводы: на самой клавише напечатано английское `delete`, `home`,
        // `page up` — на любой раскладке и в любой стране. Переведённая подпись отправила бы
        // человека искать на клавиатуре надпись, которой там нет. Тот же довод, по которому
        // не переводится `Tab` строкой выше.
        0x75: "Delete", 0x73: "Home", 0x77: "End", 0x74: "Page Up", 0x79: "Page Down",
        0x4C: "Enter", 0x47: "Clear", 0x72: "Help"
    ]

    /// Клавиши, подпись которых переводится.
    ///
    /// Их три, и все три — исторические: `Space`, `Return` и `Escape` переводились задолго до
    /// того, как таблица разрослась, и снимать перевод задним числом значило бы поменять текст
    /// на девяти языках ради единообразия — цена больше пользы. Новые клавиши переводу не
    /// подлежат (см. комментарий в `untranslatedKeyNames`).
    ///
    /// `var`, а не `let`: язык интерфейса меняется без перезапуска, и сохранённая один раз
    /// таблица застряла бы на языке первого обращения.
    private static var translatedKeyNames: [Int: String] {
        [
            0x31: Localized.text("Space"),
            0x24: Localized.text("Return"),
            0x35: Localized.text("Escape")
        ]
    }

    /// Обе половины таблицы одним словарём. Разделены они по признаку «переводится ли
    /// подпись», а не по видам клавиш: переводимая половина обязана пересчитываться на каждое
    /// обращение, непереводимая — не обязана, и держать ради этого две таблицы дешевле, чем
    /// пересобирать сотню неизменных строк на каждую отрисовку значка.
    private static var keyNames: [Int: String] {
        untranslatedKeyNames.merging(translatedKeyNames) { _, translated in translated }
    }

    /// Имя обычной клавиши для показа в цепочке значков `combination`-триггера. `"Key"`, а не
    /// keycode и не `"?"` — тот же принцип приватности, что уже применён в
    /// `HotkeyKeyCode.displayName`: сырой keycode нигде не должен всплывать в интерфейсе, а
    /// `"?"` уже занят другим смыслом (незнакомый модификатор в `glyph(forKeyCode:)`) и здесь
    /// читался бы как «сочетание сломано», а не «имя просто неизвестно».
    static func keyName(forKeyCode keyCode: Int) -> String {
        keyNames[keyCode] ?? "Key"
    }

    /// Раскладывает `ShortcutTrigger` в цепочку значков — по одному на каждую физическую
    /// клавишу, которую нажимают вместе, в том порядке, в каком их нажимают.
    ///
    /// Массив, а не единая строка: вёрстка рисует каждый значок отдельной кнопкой-клавишей,
    /// как на реальной клавиатуре (`⌥` `Space`, а не `"⌥+Space"` одним блоком) — так читается
    /// как две физические клавиши, зажатые вместе, а не как текстовая надпись.
    static func icons(forTrigger trigger: ShortcutTrigger) -> [String] {
        switch trigger {
        case .modifier(let keyCode):
            return [glyph(forKeyCode: keyCode)]
        case .combination(let keyCode, let modifiers):
            let modifierGlyphs = modifierGlyphOrder
                .filter { modifiers & $0.mask != 0 }
                .map(\.symbol)
            return modifierGlyphs + [keyName(forKeyCode: keyCode)]
        case .mouseButton(let number):
            return [Localized.text("Mouse \(number)")]
        }
    }

    /// Сторона клавиатуры для триггера — та же уточняющая подпись, что и у одиночного keyCode,
    /// но только для формы `.modifier`: у `.combination` и `.mouseButton` стороны физически
    /// нет, что нажимать — не двусмысленно (у `combination` сторону не различает и сам
    /// `CGEventTap`, см. doc-комментарий `ShortcutTrigger.combination`).
    static func side(forTrigger trigger: ShortcutTrigger) -> String? {
        guard case .modifier(let keyCode) = trigger else { return nil }
        return side(forKeyCode: keyCode)
    }
}

/// Клавиша в виде значка — как она выглядит на клавиатуре.
///
/// Ставится прямо в строку текста (`Text` + `KeycapView` в одном `HStack`), потому что
/// инструкция «нажмите ⌘» читается как одно предложение, а не как текст и отдельная картинка
/// под ним.
struct KeycapView: View {
    /// Значки в порядке отрисовки — одна запись для одиночного `keyCode` или `.modifier`,
    /// несколько для `.combination`/`.mouseButton`. `side`, если есть, уточняет только первый
    /// значок: сторона относится к модификатору, а не к сочетанию в целом.
    private let icons: [String]
    private let side: String?
    private let accessibilityText: String

    /// Размер. `inline` — внутри строки текста, `large` — самостоятельный элемент экрана.
    enum Size {
        case inline
        case large
    }

    var size: Size = .inline

    /// Полное назначение раздела «Keyboard Shortcuts» — любая из трёх форм `ShortcutTrigger`.
    /// Рисует цепочку из `KeycapLogic.icons(forTrigger:)` отдельными клавишами в ряд, как они
    /// нажимаются физически, а не единой надписью.
    init(trigger: ShortcutTrigger, size: Size = .inline) {
        let icons = KeycapLogic.icons(forTrigger: trigger)
        self.icons = icons
        self.side = KeycapLogic.side(forTrigger: trigger)
        self.accessibilityText = icons.joined(separator: " + ")
        self.size = size
    }

    private var glyphFontSize: CGFloat {
        size == .inline ? 12 : 22
    }

    private var sideFontSize: CGFloat {
        size == .inline ? 10 : 14
    }

    var body: some View {
        HStack(spacing: size == .inline ? 4 : 6) {
            ForEach(Array(icons.enumerated()), id: \.offset) { index, icon in
                keycap(icon: icon, side: index == 0 ? side : nil)
            }
        }
        .accessibilityLabel(accessibilityText)
    }

    /// Одна физическая клавиша — символ (плюс сторона у первого значка, если есть).
    private func keycap(icon: String, side: String?) -> some View {
        HStack(spacing: size == .inline ? 4 : 6) {
            if let side {
                Text(side)
                    .font(.system(size: sideFontSize, weight: .medium))
                    .foregroundStyle(KekosoTheme.textSecondary)
            }
            Text(icon)
                .font(.system(size: glyphFontSize, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)
        }
        .padding(.horizontal, size == .inline ? 7 : 14)
        .padding(.vertical, size == .inline ? 3 : 10)
        .background {
            // Клавиша выглядит клавишей за счёт двух вещей: светлого верха и тёмного низа
            // (свет падает сверху) и мягкой подложки под нижней кромкой. Плоский
            // прямоугольник читается как ярлык, а не как то, что нажимают.
            //
            // Раньше здесь стояли литералы `Color.white.opacity(...)` — клавишу показывал
            // только онбординг, а он всегда тёмный. Теперь `KeycapView` стоит и в главном
            // окне, у которого схема управляется `AppPreferences.appearance`, и белый
            // литерал на светлом фоне станет невидимым. Заменено на токены `KekosoTheme`,
            // как и весь остальной UI: `raised` — тот же приподнятый тон, которым уже
            // красят карточки (`kekosoBlock`), он и на глаз близок к прежнему верхнему
            // стопу; `stroke` — токен ровно с прежней обводкой «белый 8%», используется и
            // для заливки нижнего стопа, и для контура клавиши.
            RoundedRectangle(cornerRadius: size == .inline ? 6 : 10, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [KekosoTheme.raised, KekosoTheme.raised.opacity(0.4)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay {
                    RoundedRectangle(cornerRadius: size == .inline ? 6 : 10, style: .continuous)
                        .strokeBorder(KekosoTheme.stroke, lineWidth: 1)
                }
        }
    }
}

#Preview("Клавиши") {
    VStack(spacing: 20) {
        HStack(spacing: 8) {
            Text("Hold").foregroundStyle(KekosoTheme.textSecondary)
            KeycapView(trigger: .modifier(keyCode: HotkeyKeyCode.rightCommand))
            Text("and speak").foregroundStyle(KekosoTheme.textSecondary)
        }
        .font(.system(size: 13))

        KeycapView(trigger: .modifier(keyCode: HotkeyKeyCode.rightCommand), size: .large)
        KeycapView(trigger: .modifier(keyCode: HotkeyKeyCode.function), size: .large)
    }
    .padding(40)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Триггер: одиночный модификатор") {
    KeycapView(trigger: .modifier(keyCode: HotkeyKeyCode.rightCommand), size: .large)
        .padding(40)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}

#Preview("Триггер: комбинация") {
    KeycapView(
        trigger: .combination(keyCode: 0x31, modifiers: 0x80000),
        size: .large
    )
    .padding(40)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Триггер: кнопка мыши") {
    KeycapView(trigger: .mouseButton(number: 4), size: .large)
        .padding(40)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}
