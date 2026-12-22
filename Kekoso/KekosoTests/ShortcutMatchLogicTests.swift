//
//  ShortcutMatchLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты чистого сопоставления события с назначением (`ShortcutMatchLogic`) — без `CGEventTap`
/// и живого железа. Значения флагов и device-dependent биты берутся из `HotkeyKeyCode`, чтобы
/// тесты не разъезжались с источником правды при изменении констант.
@Suite("Сопоставление события с назначением (ShortcutMatchLogic)")
struct ShortcutMatchLogicTests {
    // Биты `CGEventFlags`, значимые для сравнения маски сочетания.
    private static let maskCommand: UInt64 = 0x100000
    private static let maskAlternate: UInt64 = 0x80000
    private static let maskControl: UInt64 = 0x40000
    private static let maskShift: UInt64 = 0x20000
    // Биты, которые не должны участвовать в сравнении маски.
    private static let maskAlphaShift: UInt64 = 0x10000
    private static let maskNumericPad: UInt64 = 0x200000
    private static let maskSecondaryFn: UInt64 = 0x800000

    // MARK: - match(bindings:keyCode:rawFlags:isDown:isAutorepeat:) — одиночный модификатор

    // Бит стороны берётся у `HotkeyKeyCode`, а не пишется здесь числом: значения сверены
    // с `IOLLEvent.h` из SDK в одном месте, и тест обязан проверять сопоставление, а не
    // держать вторую копию таблицы битов, которая однажды разойдётся с первой.

    @Test("одиночный модификатор узнаётся по device-dependent биту стороны")
    func modifierMatchesByDeviceDependentBit() throws {
        let bindings = ShortcutBindings(bindings: [
            .toggleRecording: .modifier(keyCode: HotkeyKeyCode.rightCommand)
        ])
        let pressedMask = try #require(HotkeyKeyCode.pressedMask(forKeyCode: HotkeyKeyCode.rightCommand))

        let down = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: HotkeyKeyCode.rightCommand,
            rawFlags: Self.maskCommand | pressedMask,
            isDown: false,
            isAutorepeat: false
        )
        #expect(down == .init(action: .toggleRecording, isPressed: true))

        let up = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: HotkeyKeyCode.rightCommand,
            rawFlags: 0,
            isDown: false,
            isAutorepeat: false
        )
        #expect(up == .init(action: .toggleRecording, isPressed: false))
    }

    @Test("назначенный правый Command не путается с левым")
    func modifierDoesNotConfuseSides() throws {
        let bindings = ShortcutBindings(bindings: [
            .toggleRecording: .modifier(keyCode: HotkeyKeyCode.rightCommand)
        ])
        let leftPressedMask = try #require(HotkeyKeyCode.pressedMask(forKeyCode: HotkeyKeyCode.leftCommand))

        let match = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: HotkeyKeyCode.leftCommand,
            rawFlags: Self.maskCommand | leftPressedMask,
            isDown: false,
            isAutorepeat: false
        )

        #expect(match == nil)
    }

    // MARK: - match(bindings:keyCode:rawFlags:isDown:isAutorepeat:) — комбинация

    @Test("⌥Space не срабатывает от голого Space")
    func combinationDoesNotMatchBareKey() {
        let spaceKeyCode = 0x31
        let bindings = ShortcutBindings(bindings: [
            .pushToTalk: .combination(keyCode: spaceKeyCode, modifiers: Self.maskAlternate)
        ])

        let match = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: spaceKeyCode,
            rawFlags: 0,
            isDown: true,
            isAutorepeat: false
        )

        #expect(match == nil)
    }

    @Test("⌥Space не срабатывает от ⌘⌥Space — лишний модификатор не подмножество, а другое сочетание")
    func combinationRequiresExactMask() {
        let spaceKeyCode = 0x31
        let bindings = ShortcutBindings(bindings: [
            .pushToTalk: .combination(keyCode: spaceKeyCode, modifiers: Self.maskAlternate)
        ])

        let match = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: spaceKeyCode,
            rawFlags: Self.maskCommand | Self.maskAlternate,
            isDown: true,
            isAutorepeat: false
        )

        #expect(match == nil)
    }

    @Test("⌥Space совпадает точно и различает нажатие и отпускание")
    func combinationMatchesExactlyAndTracksDirection() {
        let spaceKeyCode = 0x31
        let bindings = ShortcutBindings(bindings: [
            .pushToTalk: .combination(keyCode: spaceKeyCode, modifiers: Self.maskAlternate)
        ])

        let down = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: spaceKeyCode,
            rawFlags: Self.maskAlternate,
            isDown: true,
            isAutorepeat: false
        )
        #expect(down == .init(action: .pushToTalk, isPressed: true))

        let up = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: spaceKeyCode,
            rawFlags: Self.maskAlternate,
            isDown: false,
            isAutorepeat: false
        )
        #expect(up == .init(action: .pushToTalk, isPressed: false))
    }

    @Test("caps lock, numeric pad и secondary fn не участвуют в сравнении маски")
    func combinationIgnoresInsignificantBits() {
        let spaceKeyCode = 0x31
        let bindings = ShortcutBindings(bindings: [
            .pushToTalk: .combination(keyCode: spaceKeyCode, modifiers: Self.maskAlternate)
        ])

        let match = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: spaceKeyCode,
            rawFlags: Self.maskAlternate | Self.maskAlphaShift | Self.maskNumericPad | Self.maskSecondaryFn,
            isDown: true,
            isAutorepeat: false
        )

        #expect(match == .init(action: .pushToTalk, isPressed: true))
    }

    // MARK: - Авто-повтор

    @Test("авто-повторный keyDown даёт nil, даже если комбинация назначена и совпадает")
    func autorepeatIsDiscardedImmediately() {
        let spaceKeyCode = 0x31
        let bindings = ShortcutBindings(bindings: [
            .pushToTalk: .combination(keyCode: spaceKeyCode, modifiers: Self.maskAlternate)
        ])

        let match = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: spaceKeyCode,
            rawFlags: Self.maskAlternate,
            isDown: true,
            isAutorepeat: true
        )

        #expect(match == nil)
    }

    // MARK: - Отсутствие назначения

    @Test("keyCode без назначения даёт nil")
    func unmatchedKeyCodeGivesNil() {
        let bindings = ShortcutBindings.default

        let match = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: 0x00,
            rawFlags: 0,
            isDown: true,
            isAutorepeat: false
        )

        #expect(match == nil)
    }

    // MARK: - matchMouse(bindings:buttonNumber:isDown:)

    @Test("кнопка мыши совпадает с назначенной и различает нажатие и отпускание")
    func mouseButtonMatchesAssignedNumber() {
        let bindings = ShortcutBindings(bindings: [
            .mouse: .mouseButton(number: 4)
        ])

        let down = ShortcutMatchLogic.matchMouse(bindings: bindings, buttonNumber: 4, isDown: true)
        #expect(down == .init(action: .mouse, isPressed: true))

        let up = ShortcutMatchLogic.matchMouse(bindings: bindings, buttonNumber: 4, isDown: false)
        #expect(up == .init(action: .mouse, isPressed: false))
    }

    @Test("кнопка мыши 3 не совпадает с назначенной 4")
    func mouseButtonDoesNotMatchOtherNumber() {
        let bindings = ShortcutBindings(bindings: [
            .mouse: .mouseButton(number: 4)
        ])

        let match = ShortcutMatchLogic.matchMouse(bindings: bindings, buttonNumber: 3, isDown: true)

        #expect(match == nil)
    }

    @Test("левая кнопка мыши (0) никогда не совпадает, даже если назначена")
    func mouseButtonZeroNeverMatches() {
        let bindings = ShortcutBindings(bindings: [
            .mouse: .mouseButton(number: 0)
        ])

        let match = ShortcutMatchLogic.matchMouse(bindings: bindings, buttonNumber: 0, isDown: true)

        #expect(match == nil)
    }

    @Test("правая кнопка мыши (1) никогда не совпадает, даже если назначена")
    func mouseButtonOneNeverMatches() {
        let bindings = ShortcutBindings(bindings: [
            .mouse: .mouseButton(number: 1)
        ])

        let match = ShortcutMatchLogic.matchMouse(bindings: bindings, buttonNumber: 1, isDown: true)

        #expect(match == nil)
    }

    // MARK: - Детерминированный порядок при дубле

    @Test("при совпадении с двумя действиями возвращается первое по ShortcutAction.allCases")
    func duplicateBindingResolvesInAllCasesOrder() {
        let spaceKeyCode = 0x31
        // Искусственный дубль: два действия назначены на одно и то же сочетание. В штатной
        // работе настроек это не должно возникать, но матчинг обязан вести себя одинаково
        // от запуска к запуску, а не зависеть от порядка обхода словаря.
        let bindings = ShortcutBindings(bindings: [
            .mouse: .combination(keyCode: spaceKeyCode, modifiers: Self.maskAlternate),
            .cancelRecording: .combination(keyCode: spaceKeyCode, modifiers: Self.maskAlternate)
        ])

        let match = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: spaceKeyCode,
            rawFlags: Self.maskAlternate,
            isDown: true,
            isAutorepeat: false
        )

        #expect(match?.action == .cancelRecording, "cancelRecording идёт раньше mouse в ShortcutAction.allCases")
    }
}
