//
//  HotkeyKeyCodeTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты того, что осталось от исходного слоя хоткея после перехода на `ShortcutBindings` /
/// `ShortcutStateMachine` (см. `ShortcutStateMachineTests`): предикат отсева своих
/// синтетических событий и разбор keycode'ов, общие для всех назначаемых сочетаний.
/// Сам `CGEventTap` за протоколом и в тестах не участвует — установку тапа, съедание
/// событий и живучесть проверяет ручной сценарий (plan.md, задача 17, пункт Manual).
@Suite("Хоткей (HotkeyEventFilter / HotkeyKeyCode)")
struct HotkeyKeyCodeTests {
    // MARK: - Отсев своих синтетических событий

    @Test("событие с нашей меткой отбрасывается")
    func filterCatchesMarkedEvent() {
        #expect(HotkeyEventFilter.isOwnSyntheticEvent(
            userData: SyntheticEventMarker.value,
            sourcePID: 4242,
            ownPID: 777
        ))
    }

    @Test("событие из нашего процесса отбрасывается даже без метки")
    func filterCatchesOwnProcessEvent() {
        #expect(HotkeyEventFilter.isOwnSyntheticEvent(userData: 0, sourcePID: 777, ownPID: 777))
    }

    @Test("чужое событие без метки проходит — иначе хоткей не работал бы вовсе")
    func filterPassesForeignEvent() {
        #expect(!HotkeyEventFilter.isOwnSyntheticEvent(userData: 0, sourcePID: 4242, ownPID: 777))
    }

    // MARK: - Разбор keycode'ов

    @Test("левый и правый Command различаются по отдельным device-dependent битам")
    func leftAndRightCommandAreDistinguishable() {
        let rightMask = HotkeyKeyCode.pressedMask(forKeyCode: HotkeyKeyCode.rightCommand)
        let leftMask = HotkeyKeyCode.pressedMask(forKeyCode: HotkeyKeyCode.leftCommand)

        #expect(rightMask != nil)
        #expect(leftMask != nil)
        #expect(rightMask != leftMask)
    }

    @Test("удержание правого Command не читается как удержание левого")
    func rightCommandDoesNotLookLikeLeft() {
        let rightHeld = HotkeyKeyCode.pressedMask(forKeyCode: HotkeyKeyCode.rightCommand) ?? 0

        #expect(HotkeyKeyCode.isPressed(keyCode: HotkeyKeyCode.rightCommand, rawFlags: rightHeld))
        #expect(!HotkeyKeyCode.isPressed(keyCode: HotkeyKeyCode.leftCommand, rawFlags: rightHeld))
    }

    @Test("отпускание читается как отсутствие бита")
    func releaseReadsAsNotPressed() {
        #expect(!HotkeyKeyCode.isPressed(keyCode: HotkeyKeyCode.rightCommand, rawFlags: 0))
    }

    @Test("незнакомый keycode не выдаёт себя за нажатый и не попадает в лог сырым")
    func unknownKeyCodeIsNeitherPressedNorLogged() {
        let letterK = 0x28

        #expect(HotkeyKeyCode.pressedMask(forKeyCode: letterK) == nil)
        #expect(!HotkeyKeyCode.isPressed(keyCode: letterK, rawFlags: .max))
        #expect(HotkeyKeyCode.displayName(forKeyCode: letterK) == "key")
    }

    @Test("все девять модификаторов допустимы хоткеем и у каждого свой бит")
    func allNineModifiersAreSupportedWithDistinctBits() {
        let modifiers = [
            HotkeyKeyCode.rightCommand, HotkeyKeyCode.leftCommand,
            HotkeyKeyCode.leftShift, HotkeyKeyCode.rightShift,
            HotkeyKeyCode.leftOption, HotkeyKeyCode.rightOption,
            HotkeyKeyCode.leftControl, HotkeyKeyCode.rightControl,
            HotkeyKeyCode.function
        ]

        #expect(HotkeyKeyCode.supported.count == 9)
        for keyCode in modifiers {
            #expect(HotkeyKeyCode.supported.contains(keyCode))
        }

        let masks = modifiers.compactMap { HotkeyKeyCode.pressedMask(forKeyCode: $0) }
        #expect(masks.count == modifiers.count, "у каждого модификатора должен быть свой бит")
        #expect(Set(masks).count == masks.count, "биты не должны повторяться")
    }

    @Test("левый и правый Shift различаются по стороне")
    func leftAndRightShiftAreDistinguishable() {
        let leftHeld = HotkeyKeyCode.pressedMask(forKeyCode: HotkeyKeyCode.leftShift) ?? 0

        #expect(HotkeyKeyCode.isPressed(keyCode: HotkeyKeyCode.leftShift, rawFlags: leftHeld))
        #expect(!HotkeyKeyCode.isPressed(keyCode: HotkeyKeyCode.rightShift, rawFlags: leftHeld))
    }

    @Test("левый и правый Option различаются по стороне")
    func leftAndRightOptionAreDistinguishable() {
        let rightHeld = HotkeyKeyCode.pressedMask(forKeyCode: HotkeyKeyCode.rightOption) ?? 0

        #expect(HotkeyKeyCode.isPressed(keyCode: HotkeyKeyCode.rightOption, rawFlags: rightHeld))
        #expect(!HotkeyKeyCode.isPressed(keyCode: HotkeyKeyCode.leftOption, rawFlags: rightHeld))
    }

    @Test("левый и правый Control различаются по стороне")
    func leftAndRightControlAreDistinguishable() {
        let leftHeld = HotkeyKeyCode.pressedMask(forKeyCode: HotkeyKeyCode.leftControl) ?? 0

        #expect(HotkeyKeyCode.isPressed(keyCode: HotkeyKeyCode.leftControl, rawFlags: leftHeld))
        #expect(!HotkeyKeyCode.isPressed(keyCode: HotkeyKeyCode.rightControl, rawFlags: leftHeld))
    }

    @Test("displayName модификаторов называет сторону, а буквенная клавиша не содержит цифр keycode")
    func displayNameNamesModifiersAndHidesRawKeyCodeForLetters() {
        #expect(HotkeyKeyCode.displayName(forKeyCode: HotkeyKeyCode.leftShift) == "left Shift")
        #expect(HotkeyKeyCode.displayName(forKeyCode: HotkeyKeyCode.rightShift) == "right Shift")
        #expect(HotkeyKeyCode.displayName(forKeyCode: HotkeyKeyCode.leftOption) == "left Option")
        #expect(HotkeyKeyCode.displayName(forKeyCode: HotkeyKeyCode.rightOption) == "right Option")
        #expect(HotkeyKeyCode.displayName(forKeyCode: HotkeyKeyCode.leftControl) == "left Control")
        #expect(HotkeyKeyCode.displayName(forKeyCode: HotkeyKeyCode.rightControl) == "right Control")

        let letterA = 0x00
        let name = HotkeyKeyCode.displayName(forKeyCode: letterA)
        #expect(name == "key")
        #expect(!name.contains(where: { $0.isNumber }))
    }
}
