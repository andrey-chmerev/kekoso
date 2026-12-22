//
//  ShortcutRecorderLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты чистых правил рекордера сочетаний (`ShortcutRecorderLogic`) — без живого окна
/// настроек и без `NSEvent`-монитора.
@Suite("Правила рекордера сочетаний (ShortcutRecorderLogic)")
struct ShortcutRecorderLogicTests {
    // Биты `CGEventFlags`, значимые для сравнения маски сочетания — те же значения, что
    // в `ShortcutMatchLogic`/`HotkeyKeyCode.pressedMask`.
    private static let maskCommand: UInt64 = 0x100000
    private static let maskAlternate: UInt64 = 0x80000
    private static let maskShift: UInt64 = 0x20000
    private static let maskAlphaShift: UInt64 = 0x10000

    // MARK: - Esc и Backspace

    @Test("Esc в режиме записи отменяет запись, а не назначает Esc")
    func escapeCancelsRecording() {
        var state = ShortcutRecorderLogic.RecorderState()
        let outcome = state.handle(.escape, slot: .toggleRecording, bindings: .default)
        #expect(outcome == .cancel)
    }

    @Test("Backspace очищает слот")
    func backspaceClearsSlot() {
        var state = ShortcutRecorderLogic.RecorderState()
        let outcome = state.handle(.clear, slot: .toggleRecording, bindings: .default)
        #expect(outcome == .clear)
    }

    // MARK: - Фиксация модификатора по отпусканию

    @Test("одиночный модификатор без предшествующего keyDown назначается по отпусканию")
    func bareModifierAssignsOnRelease() {
        var state = ShortcutRecorderLogic.RecorderState()
        let outcome = state.handle(
            .modifierReleased(keyCode: HotkeyKeyCode.rightOption),
            slot: .pushToTalk,
            bindings: ShortcutBindings(bindings: [:])
        )
        #expect(outcome == .assign(.modifier(keyCode: HotkeyKeyCode.rightOption)))
    }

    @Test("keyDown между нажатием и отпусканием модификатора фиксирует комбинацию, а не голый модификатор")
    func keyDownFixesCombinationOverModifierRelease() {
        var state = ShortcutRecorderLogic.RecorderState()
        let empty = ShortcutBindings(bindings: [:])

        let combinationOutcome = state.handle(
            .keyDown(keyCode: 0x31, modifiers: Self.maskAlternate),
            slot: .toggleRecording,
            bindings: empty
        )
        #expect(combinationOutcome == .assign(.combination(keyCode: 0x31, modifiers: Self.maskAlternate)))

        // Отпускание модификатора, участвовавшего в уже зафиксированной комбинации, не должно
        // переопределить решение на голый `.modifier(⌥)` — сессия уже "устоялась" на keyDown.
        let releaseOutcome = state.handle(
            .modifierReleased(keyCode: HotkeyKeyCode.leftOption),
            slot: .toggleRecording,
            bindings: empty
        )
        #expect(releaseOutcome == combinationOutcome)
    }

    @Test("незначащие биты модификаторов (caps lock) не попадают в назначенную комбинацию")
    func combinationMasksInsignificantBits() {
        var state = ShortcutRecorderLogic.RecorderState()
        let outcome = state.handle(
            .keyDown(keyCode: 0x31, modifiers: Self.maskAlternate | Self.maskAlphaShift),
            slot: .toggleRecording,
            bindings: ShortcutBindings(bindings: [:])
        )
        #expect(outcome == .assign(.combination(keyCode: 0x31, modifiers: Self.maskAlternate)))
    }

    // MARK: - Мышь

    @Test("левый клик отвергается с причиной")
    func leftClickIsRejected() throws {
        var state = ShortcutRecorderLogic.RecorderState()
        let outcome = state.handle(.mouseDown(button: 0), slot: .mouse, bindings: .default)
        guard case .reject(let reason) = outcome else {
            Issue.record("ожидался .reject, получено \(outcome)")
            return
        }
        #expect(!reason.isEmpty)
    }

    @Test("правый клик тоже отвергается")
    func rightClickIsRejected() {
        var state = ShortcutRecorderLogic.RecorderState()
        let outcome = state.handle(.mouseDown(button: 1), slot: .mouse, bindings: .default)
        guard case .reject = outcome else {
            Issue.record("ожидался .reject, получено \(outcome)")
            return
        }
    }

    @Test("кнопка мыши со второй назначается в мышиный слот")
    func mouseButtonFromSecondAssignsToMouseSlot() {
        var state = ShortcutRecorderLogic.RecorderState()
        let outcome = state.handle(.mouseDown(button: 4), slot: .mouse, bindings: .default)
        #expect(outcome == .assign(.mouseButton(number: 4)))
    }

    @Test("клавиатурное сочетание в мышином слоте отвергается")
    func keyboardInputRejectedInMouseSlot() {
        var state = ShortcutRecorderLogic.RecorderState()
        let outcome = state.handle(
            .modifierReleased(keyCode: HotkeyKeyCode.rightOption),
            slot: .mouse,
            bindings: .default
        )
        guard case .reject = outcome else {
            Issue.record("ожидался .reject, получено \(outcome)")
            return
        }
    }

    @Test("кнопка мыши в немышином слоте отвергается")
    func mouseButtonRejectedInNonMouseSlot() {
        var state = ShortcutRecorderLogic.RecorderState()
        let outcome = state.handle(.mouseDown(button: 4), slot: .toggleRecording, bindings: .default)
        guard case .reject = outcome else {
            Issue.record("ожидался .reject, получено \(outcome)")
            return
        }
    }

    @Test("отказ не устаканивает сессию — следующее валидное нажатие в той же сессии назначается")
    func rejectDoesNotSettleSession() {
        // REV-5: `.reject` обязан оставлять слот в режиме записи, а не замораживать его на первой
        // неудачной попытке — например, случайном левом клике в мышином слоте. Мутация
        // `if case .assign = outcome { settled = outcome }` → `settled = outcome` без условия
        // заморозила бы рекордер уже на этом отказе и вернула бы его же на второй вызов вместо
        // настоящего исхода второго события — тест ловит именно эту мутацию.
        var state = ShortcutRecorderLogic.RecorderState()
        let rejected = state.handle(.mouseDown(button: 0), slot: .mouse, bindings: .default)
        guard case .reject = rejected else {
            Issue.record("ожидался .reject, получено \(rejected)")
            return
        }

        let outcome = state.handle(.mouseDown(button: 4), slot: .mouse, bindings: .default)
        #expect(outcome == .assign(.mouseButton(number: 4)))
    }

    // MARK: - Конфликты

    @Test("попытка назначить занятое сочетание называет занявшее действие")
    func conflictNamesOwningAction() {
        let bindings = ShortcutBindings(bindings: [
            .toggleRecording: .combination(keyCode: 0x31, modifiers: Self.maskAlternate)
        ])
        var state = ShortcutRecorderLogic.RecorderState()
        let outcome = state.handle(
            .keyDown(keyCode: 0x31, modifiers: Self.maskAlternate),
            slot: .cancelRecording,
            bindings: bindings
        )
        guard case .reject(let reason) = outcome else {
            Issue.record("ожидался .reject, получено \(outcome)")
            return
        }
        #expect(reason.contains("Toggle Recording"))
    }

    @Test("Push to Talk на сочетание, уже занятое Toggle Recording, отвергается без исключений")
    func toggleAndPushToTalkConflictWithoutException() {
        // REV-13: именно для пары Toggle ↔ Push to Talk research.md сначала заводил исключение
        // из R10 (короткое нажатие переключает запись, удержание — Push to Talk, по образцу
        // superwhisper — Decision Log, 2026-08-24 «Toggle и Push to Talk могут делить одно
        // сочетание»), а затем тем же днём отменил его («Совместное назначение Toggle и Push to
        // Talk отложено» — отправлено в Out of Scope). R10 сейчас действует без исключений для
        // всех пар слотов; этот тест ловит именно регресс исключения для этой конкретной пары —
        // возврат его, скажем, через `slot != .pushToTalk` в проверке конфликта, а не через
        // общее ослабление R10, который отдельным тестом на Toggle/Cancel не поймать.
        let bindings = ShortcutBindings(bindings: [
            .toggleRecording: .combination(keyCode: 0x31, modifiers: Self.maskAlternate)
        ])
        var state = ShortcutRecorderLogic.RecorderState()
        let outcome = state.handle(
            .keyDown(keyCode: 0x31, modifiers: Self.maskAlternate),
            slot: .pushToTalk,
            bindings: bindings
        )
        guard case .reject(let reason) = outcome else {
            Issue.record("ожидался .reject, получено \(outcome)")
            return
        }
        #expect(reason.contains("Toggle Recording"))
    }

    @Test("переназначение слота тем же значением не считается конфликтом с самим собой")
    func reassigningSameSlotIsNotConflict() {
        let bindings = ShortcutBindings(bindings: [
            .toggleRecording: .combination(keyCode: 0x31, modifiers: Self.maskAlternate)
        ])
        let owner = ShortcutRecorderLogic.conflict(
            of: .combination(keyCode: 0x31, modifiers: Self.maskAlternate),
            with: bindings,
            assigningTo: .toggleRecording
        )
        #expect(owner == nil)
    }

    @Test("свободное сочетание не конфликтует")
    func freeTriggerHasNoConflict() {
        let owner = ShortcutRecorderLogic.conflict(
            of: .modifier(keyCode: HotkeyKeyCode.leftShift),
            with: .default,
            assigningTo: .pushToTalk
        )
        #expect(owner == nil)
    }

    // MARK: - Предупреждения

    @Test("у комбинации с буквой есть предупреждение про Secure Input")
    func combinationHasSecureInputWarning() {
        let warning = ShortcutRecorderLogic.warning(for: .combination(keyCode: 0x31, modifiers: Self.maskAlternate))
        #expect(warning != nil)
    }

    @Test("у правого Command предупреждения нет")
    func rightCommandHasNoWarning() {
        let warning = ShortcutRecorderLogic.warning(for: .modifier(keyCode: HotkeyKeyCode.rightCommand))
        #expect(warning == nil)
    }

    @Test("левый Command переиспользует предупреждение ConfigurationLogic")
    func leftCommandReusesConfigurationWarning() {
        let warning = ShortcutRecorderLogic.warning(for: .modifier(keyCode: HotkeyKeyCode.leftCommand))
        #expect(warning == ConfigurationLogic.keyWarning(for: HotkeyKeyCode.leftCommand))
    }

    @Test("у Fn предупреждение про внешние клавиатуры и Do Nothing")
    func functionKeyWarnsAboutExternalKeyboardsAndSystemSetting() throws {
        let warning = try #require(ShortcutRecorderLogic.warning(for: .modifier(keyCode: HotkeyKeyCode.function)))
        #expect(warning.contains("external"))
        #expect(warning.contains("Do Nothing"))
    }

    @Test("у кнопки мыши предупреждения нет")
    func mouseButtonHasNoWarning() {
        let warning = ShortcutRecorderLogic.warning(for: .mouseButton(number: 4))
        #expect(warning == nil)
    }

    // MARK: - Подписи

    @Test("displayName модификатора со стороной")
    func displayNameForModifier() {
        #expect(ShortcutRecorderLogic.displayName(for: .modifier(keyCode: HotkeyKeyCode.rightCommand)) == "Right ⌘")
    }

    @Test("displayName комбинации собирает символы модификаторов и клавишу")
    func displayNameForCombination() {
        let name = ShortcutRecorderLogic.displayName(for: .combination(keyCode: 0x31, modifiers: Self.maskAlternate))
        #expect(name == "⌥Space")
    }

    @Test("displayName кнопки мыши")
    func displayNameForMouseButton() {
        #expect(ShortcutRecorderLogic.displayName(for: .mouseButton(number: 4)) == "Mouse 4")
    }
}
