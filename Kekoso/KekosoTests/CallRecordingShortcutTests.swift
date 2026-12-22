//
//  CallRecordingShortcutTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты пятого слота сочетаний — запуска и остановки записи созвона.
///
/// Главное, что здесь закрепляется: запись созвона **не** трогает сессию диктовки. Если это
/// когда-нибудь перестанет быть правдой, человек на созвоне обнаружит, что его хоткей записи
/// заодно начинает или обрывает диктовку.
@Suite("Сочетание записи созвона")
struct CallRecordingShortcutTests {
    @Test("Слот записи созвона не участвует в сессии диктовки")
    func callRecordingIsOutsideDictationSession() {
        #expect(!ShortcutAction.callRecording.belongsToDictationSession)

        for action in ShortcutAction.allCases where action != .callRecording {
            #expect(action.belongsToDictationSession)
        }
    }

    @Test("Машина состояний диктовки игнорирует запись созвона, даже если действие в неё попадёт")
    func stateMachineIgnoresCallRecording() {
        var machine = ShortcutStateMachine()
        let pressed = machine.handle(.key(action: .callRecording, isPressed: true), at: 0)
        let released = machine.handle(.key(action: .callRecording, isPressed: false), at: 1)

        #expect(pressed == .ignored)
        #expect(released == .ignored)
    }

    @Test("Запись созвона не мешает начать диктовку и не обрывает её")
    func callRecordingDoesNotDisturbDictation() {
        var machine = ShortcutStateMachine()
        let started = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 0)
        let duringCall = machine.handle(.key(action: .callRecording, isPressed: true), at: 1)
        let stopped = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 2)

        #expect(started.effects.contains { if case .start = $0 { return true } else { return false } })
        #expect(duringCall == .ignored)
        #expect(stopped.effects.contains { if case .end = $0 { return true } else { return false } })
    }

    @Test("По умолчанию слот пуст — жест человек назначает сам")
    func slotIsEmptyByDefault() {
        #expect(ShortcutBindings.default.bindings[.callRecording] == nil)
    }

    @Test("Пустой слот не совпадает ни с одним событием")
    func emptySlotNeverMatches() {
        let bindings = ShortcutBindings.default
        let match = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: HotkeyKeyCode.escape,
            rawFlags: 0,
            isDown: true,
            isAutorepeat: false
        )
        #expect(match?.action != .callRecording)
    }

    @Test("Назначенное сочетание опознаётся именно как запись созвона")
    func assignedShortcutMatches() {
        var bindings = ShortcutBindings.default
        bindings.bindings[.callRecording] = .modifier(keyCode: HotkeyKeyCode.rightOption)

        let match = ShortcutMatchLogic.match(
            bindings: bindings,
            keyCode: HotkeyKeyCode.rightOption,
            rawFlags: HotkeyKeyCode.pressedMask(forKeyCode: HotkeyKeyCode.rightOption) ?? 0,
            isDown: true,
            isAutorepeat: false
        )

        #expect(match?.action == .callRecording)
    }

    @Test("Прежние четыре назначения переживают добавление пятого слота")
    func existingBindingsSurviveTheNewSlot() throws {
        var bindings = ShortcutBindings.default
        bindings.bindings[.pushToTalk] = .combination(keyCode: HotkeyKeyCode.escape, modifiers: 0)
        bindings.bindings[.callRecording] = .modifier(keyCode: HotkeyKeyCode.rightOption)

        let data = try JSONEncoder().encode(bindings)
        let restored = try JSONDecoder().decode(ShortcutBindings.self, from: data)

        #expect(restored.bindings[.toggleRecording] == .modifier(keyCode: HotkeyKeyCode.rightCommand))
        #expect(restored.bindings[.pushToTalk] == .combination(keyCode: HotkeyKeyCode.escape, modifiers: 0))
        #expect(restored.bindings[.callRecording] == .modifier(keyCode: HotkeyKeyCode.rightOption))
    }

    @Test("Ключ хранения слота стабилен — переименование задним числом сломало бы настройки")
    func rawValueIsStable() {
        #expect(ShortcutAction.callRecording.rawValue == "callRecording")
    }
}
