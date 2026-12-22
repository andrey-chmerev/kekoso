//
//  ShortcutRecorderInputLogicTests.swift
//  KekosoTests
//

import AppKit
import Foundation
import Testing
@testable import Kekoso

/// Тесты перевода физического `NSEvent` в `ShortcutRecorderLogic.RecorderInput`
/// (`ShortcutRecorderInputLogic`) — без единого живого `NSEvent`, чистыми примитивами.
@Suite("Перевод события в вход рекордера (ShortcutRecorderInputLogic)")
struct ShortcutRecorderInputLogicTests {
    // MARK: - eventKind(for:) — диспетчеризация типа события (WARN из ревью тестов)

    @Test("keyDown маппится в EventKind.keyDown")
    func eventKindMapsKeyDown() {
        #expect(ShortcutRecorderInputLogic.eventKind(for: .keyDown) == .keyDown)
    }

    @Test("flagsChanged маппится в EventKind.flagsChanged")
    func eventKindMapsFlagsChanged() {
        #expect(ShortcutRecorderInputLogic.eventKind(for: .flagsChanged) == .flagsChanged)
    }

    @Test("otherMouseDown маппится в EventKind.otherMouseDown")
    func eventKindMapsOtherMouseDown() {
        #expect(ShortcutRecorderInputLogic.eventKind(for: .otherMouseDown) == .otherMouseDown)
    }

    @Test("неинтересный тип события (например, mouseMoved) маппится в nil")
    func eventKindIgnoresUninterestingTypes() {
        #expect(ShortcutRecorderInputLogic.eventKind(for: .mouseMoved) == nil)
    }
    @Test("Esc на keyDown перехватывается как отмена, а не как кандидат на назначение")
    func escapeIsIntercepted() {
        let input = ShortcutRecorderInputLogic.recorderInput(
            for: .keyDown,
            keyCode: HotkeyKeyCode.escape,
            rawFlags: 0,
            mouseButton: 0
        )
        #expect(input == .escape)
    }

    @Test("Backspace на keyDown перехватывается как очистка слота")
    func backspaceIsIntercepted() {
        let input = ShortcutRecorderInputLogic.recorderInput(
            for: .keyDown,
            keyCode: ShortcutRecorderInputLogic.deleteKeyCode,
            rawFlags: 0,
            mouseButton: 0
        )
        #expect(input == .clear)
    }

    @Test("обычная клавиша на keyDown становится комбинацией с текущей маской модификаторов")
    func ordinaryKeyDownBecomesCombination() {
        let input = ShortcutRecorderInputLogic.recorderInput(
            for: .keyDown,
            keyCode: 0x31,
            rawFlags: 0x80000,
            mouseButton: 0
        )
        #expect(input == .keyDown(keyCode: 0x31, modifiers: 0x80000))
    }

    @Test("flagsChanged со взведённым device-dependent битом стороны — ещё не решение")
    func flagsChangedWithPressedBitProducesNothing() throws {
        let mask = try #require(HotkeyKeyCode.pressedMask(forKeyCode: HotkeyKeyCode.rightOption))
        let input = ShortcutRecorderInputLogic.recorderInput(
            for: .flagsChanged,
            keyCode: HotkeyKeyCode.rightOption,
            rawFlags: mask,
            mouseButton: 0
        )
        #expect(input == nil)
    }

    @Test("flagsChanged со снятым битом фиксирует модификатор по отпусканию")
    func flagsChangedWithClearedBitFixesModifierRelease() {
        let input = ShortcutRecorderInputLogic.recorderInput(
            for: .flagsChanged,
            keyCode: HotkeyKeyCode.rightOption,
            rawFlags: 0,
            mouseButton: 0
        )
        #expect(input == .modifierReleased(keyCode: HotkeyKeyCode.rightOption))
    }

    @Test("flagsChanged неподдерживаемого keycode игнорируется целиком")
    func flagsChangedForUnsupportedKeyCodeIsIgnored() {
        // 0x00 (клавиша `A`) не входит в `HotkeyKeyCode.supported` — рекордер не назначает
        // хоткей по клавишам, у которых нет своего device-dependent бита в `flagsChanged`.
        let input = ShortcutRecorderInputLogic.recorderInput(
            for: .flagsChanged,
            keyCode: 0x00,
            rawFlags: 0,
            mouseButton: 0
        )
        #expect(input == nil)
    }

    @Test("otherMouseDown становится кнопкой мыши с её номером")
    func otherMouseDownBecomesMouseButton() {
        let input = ShortcutRecorderInputLogic.recorderInput(
            for: .otherMouseDown,
            keyCode: 0,
            rawFlags: 0,
            mouseButton: 4
        )
        #expect(input == .mouseDown(button: 4))
    }
}
