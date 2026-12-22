//
//  KeycapViewModelTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso

/// Тесты правил показа клавиши значком. Проверяется главное: символ совпадает с тем, что
/// написано на физической клавише, а сторона показывается ровно там, где клавиш две.
/// Как это выглядит — ручная проверка, здесь только соответствие символа клавише.
@Suite("Клавиша значком (KeycapLogic)")
struct KeycapViewModelTests {
    @Test("у Command показывается тот же символ, что напечатан на клавише")
    func commandUsesItsPrintedGlyph() {
        #expect(KeycapLogic.glyph(forKeyCode: HotkeyKeyCode.rightCommand) == "⌘")
        #expect(KeycapLogic.glyph(forKeyCode: HotkeyKeyCode.leftCommand) == "⌘")
    }

    @Test("сторона уточняется только там, где клавиш две")
    func sideIsShownOnlyWhenItMatters() {
        #expect(KeycapLogic.side(forKeyCode: HotkeyKeyCode.rightCommand) == "Right")
        #expect(KeycapLogic.side(forKeyCode: HotkeyKeyCode.leftCommand) == "Left")
        #expect(KeycapLogic.side(forKeyCode: HotkeyKeyCode.function) == nil, "клавиша Fn на клавиатуре одна")
        #expect(KeycapLogic.side(forKeyCode: HotkeyKeyCode.escape) == nil)
    }

    @Test("у Fn и Esc символ — их собственная надпись, а не значок Command")
    func nonCommandKeysKeepTheirOwnLabels() {
        #expect(KeycapLogic.glyph(forKeyCode: HotkeyKeyCode.function) == "fn")
        #expect(KeycapLogic.glyph(forKeyCode: HotkeyKeyCode.escape) == "esc")
    }

    @Test("незнакомая клавиша не остаётся пустой кнопкой")
    func unknownKeyStillRendersSomething() {
        #expect(!KeycapLogic.glyph(forKeyCode: 0x99).isEmpty, "пустой значок читается как поломка отрисовки")
    }

    @Test("каждая назначаемая клавиша имеет свой значок")
    func everySupportedKeyHasAGlyph() {
        let glyphs = HotkeyKeyCode.supported.map { KeycapLogic.glyph(forKeyCode: $0) }

        #expect(!glyphs.contains("?"), "клавишу, которую можно выбрать, обязательно есть чем показать")
    }

    @Test("одиночный модификатор-триггер рисуется тем же значком и той же стороной, что и обычный keyCode")
    func modifierTriggerMatchesKeyCodeGlyphAndSide() {
        let trigger = ShortcutTrigger.modifier(keyCode: HotkeyKeyCode.rightCommand)

        #expect(KeycapLogic.icons(forTrigger: trigger) == ["⌘"])
        #expect(KeycapLogic.side(forTrigger: trigger) == "Right", "правый ⌘ по-прежнему рисуется символом со стороной")
    }

    @Test("⌥Space рисуется цепочкой из ⌥ и Space, а не одним неизвестным значком")
    func optionSpaceRendersAsTwoSeparateGlyphs() {
        let trigger = ShortcutTrigger.combination(keyCode: 0x31, modifiers: 0x80000)

        #expect(KeycapLogic.icons(forTrigger: trigger) == ["⌥", "Space"])
    }

    @Test("модификаторы комбинации идут в порядке ⌃ ⌥ ⇧ ⌘ — как их печатает сама macOS")
    func combinationModifierOrderMatchesMacOSConvention() {
        let allModifiers: UInt64 = 0x100000 | 0x80000 | 0x40000 | 0x20000
        let trigger = ShortcutTrigger.combination(keyCode: HotkeyKeyCode.escape, modifiers: allModifiers)

        #expect(KeycapLogic.icons(forTrigger: trigger) == ["⌃", "⌥", "⇧", "⌘", "Escape"])
    }

    @Test("кнопка мыши подписывается своим номером")
    func mouseButtonShowsItsNumber() {
        #expect(KeycapLogic.icons(forTrigger: .mouseButton(number: 4)) == ["Mouse 4"])
    }

    @Test("пунктуация подписывается своим символом, а не заглушкой Key")
    func punctuationKeysHaveTheirOwnLabels() {
        // Поле 2026-09-01: назначенный ⌘\ показывался в настройках как `⌘ Key` — назначение
        // переставало читаться ровно там, где человек его и проверяет.
        #expect(KeycapLogic.icons(forTrigger: .combination(keyCode: 0x2A, modifiers: 0x100000)) == ["⌘", "\\"])
        #expect(KeycapLogic.keyName(forKeyCode: 0x1B) == "-")
        #expect(KeycapLogic.keyName(forKeyCode: 0x18) == "=")
        #expect(KeycapLogic.keyName(forKeyCode: 0x21) == "[")
        #expect(KeycapLogic.keyName(forKeyCode: 0x1E) == "]")
        #expect(KeycapLogic.keyName(forKeyCode: 0x29) == ";")
        #expect(KeycapLogic.keyName(forKeyCode: 0x27) == "'")
        #expect(KeycapLogic.keyName(forKeyCode: 0x2B) == ",")
        #expect(KeycapLogic.keyName(forKeyCode: 0x2F) == ".")
        #expect(KeycapLogic.keyName(forKeyCode: 0x2C) == "/")
        #expect(KeycapLogic.keyName(forKeyCode: 0x32) == "`")
    }

    @Test("F-ряд подписывается номером клавиши")
    func functionRowKeysAreNamedByTheirNumber() {
        #expect(KeycapLogic.keyName(forKeyCode: 0x7A) == "F1")
        #expect(KeycapLogic.keyName(forKeyCode: 0x6F) == "F12")
        #expect(KeycapLogic.keyName(forKeyCode: 0x5A) == "F20")
    }

    @Test("клавиши правки и навигации подписываются словом")
    func editingKeysAreNamedByWord() {
        #expect(KeycapLogic.keyName(forKeyCode: 0x75) == "Delete")
        #expect(KeycapLogic.keyName(forKeyCode: 0x73) == "Home")
        #expect(KeycapLogic.keyName(forKeyCode: 0x77) == "End")
        #expect(KeycapLogic.keyName(forKeyCode: 0x74) == "Page Up")
        #expect(KeycapLogic.keyName(forKeyCode: 0x79) == "Page Down")
    }

    @Test("цифра основного ряда и цифра блока различаются подписью — это разные клавиши")
    func keypadDigitsAreDistinguishableFromTheMainRow() {
        #expect(KeycapLogic.keyName(forKeyCode: 0x12) == "1", "клавиша 1 основного ряда")
        #expect(KeycapLogic.keyName(forKeyCode: 0x53) == "Num 1", "клавиша 1 цифрового блока")
        #expect(KeycapLogic.keyName(forKeyCode: 0x4C) == "Enter", "Enter блока — не Return основной клавиатуры")
    }

    @Test("незнакомая обычная клавиша в комбинации получает подпись Key, а не keycode и не «?»")
    func unknownKeyNameFallsBackToGenericLabel() {
        let trigger = ShortcutTrigger.combination(keyCode: 0x99, modifiers: 0)

        #expect(KeycapLogic.icons(forTrigger: trigger) == ["Key"])
    }

    @Test("у комбинации и у кнопки мыши стороны нет — сторону модификатора внутри сочетания уточнять не нужно")
    func onlyModifierTriggerHasASide() {
        #expect(KeycapLogic.side(forTrigger: .combination(keyCode: 0x31, modifiers: 0x80000)) == nil)
        #expect(KeycapLogic.side(forTrigger: .mouseButton(number: 4)) == nil)
    }
}
