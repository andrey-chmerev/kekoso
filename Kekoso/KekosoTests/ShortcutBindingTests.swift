//
//  ShortcutBindingTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

@Suite("ShortcutBindings — модель сочетания и её кодирование")
struct ShortcutBindingTests {
    @Test(".default даёт ровно два назначения — Toggle правым ⌘ и Cancel Esc")
    func defaultBindings() {
        let bindings = ShortcutBindings.default

        #expect(bindings.bindings.count == 2)
        #expect(bindings.bindings[.toggleRecording] == .modifier(keyCode: HotkeyKeyCode.rightCommand))
        #expect(bindings.bindings[.cancelRecording] == .combination(keyCode: HotkeyKeyCode.escape, modifiers: 0))
        #expect(bindings.bindings[.pushToTalk] == nil)
        #expect(bindings.bindings[.mouse] == nil)
    }

    @Test("ShortcutAction.allCases содержит все шесть слотов, диктовочные — первыми")
    func actionCases() {
        // Порядок значим: по нему `ShortcutMatchLogic.match` обходит назначения, и он обязан
        // быть детерминированным. Перевод диктовки идёт сразу за мышиным слотом — это ещё
        // одна полноценная сессия диктовки (R11); запись созвона стоит последней — она
        // единственная не из сессии диктовки.
        #expect(ShortcutAction.allCases == [
            .toggleRecording, .cancelRecording, .pushToTalk, .mouse, .translateDictation, .callRecording
        ])
        #expect(ShortcutAction.allCases.count == 6)
    }

    @Test("три формы триггера конструируются и различаются между собой")
    func triggerForms() {
        let modifier = ShortcutTrigger.modifier(keyCode: HotkeyKeyCode.rightCommand)
        let combination = ShortcutTrigger.combination(keyCode: 49, modifiers: 0x80000)
        let mouse = ShortcutTrigger.mouseButton(number: 3)

        #expect(modifier != combination)
        #expect(combination != mouse)
        #expect(mouse != modifier)
    }

    @Test("кодирование и декодирование через JSONEncoder/JSONDecoder возвращает равный объект")
    func encodeDecodeRoundTrip() throws {
        let bindings = ShortcutBindings(bindings: [
            .toggleRecording: .modifier(keyCode: HotkeyKeyCode.rightCommand),
            .cancelRecording: .combination(keyCode: HotkeyKeyCode.escape, modifiers: 0),
            .pushToTalk: .combination(keyCode: 49, modifiers: 0x80000),
            .mouse: .mouseButton(number: 3),
            // Шестое действие (R11) — тот же путь кодирования, что у остальных пяти, без
            // особого случая для нового rawValue.
            .translateDictation: .combination(keyCode: 45, modifiers: 0x40000)
        ])

        let data = try JSONEncoder().encode(bindings)
        let decoded = try JSONDecoder().decode(ShortcutBindings.self, from: data)

        #expect(decoded == bindings)
    }

    @Test("пустой набор назначений тоже переживает кодирование и декодирование")
    func emptyBindingsRoundTrip() throws {
        let bindings = ShortcutBindings(bindings: [:])

        let data = try JSONEncoder().encode(bindings)
        let decoded = try JSONDecoder().decode(ShortcutBindings.self, from: data)

        #expect(decoded == bindings)
        #expect(decoded.bindings.isEmpty)
    }

    @Test("неизвестное действие в JSON пропускается, остальные назначения разбираются")
    func unknownActionIsSkippedDuringDecode() throws {
        let bindings = ShortcutBindings(bindings: [
            .toggleRecording: .modifier(keyCode: HotkeyKeyCode.rightCommand),
            .cancelRecording: .combination(keyCode: HotkeyKeyCode.escape, modifiers: 0)
        ])
        let data = try JSONEncoder().encode(bindings)
        guard let json = String(data: data, encoding: .utf8) else {
            Issue.record("не удалось получить строку JSON из закодированных назначений")
            return
        }
        // Подменяем известное действие на строку, которой нет ни в одном кейсе
        // ShortcutAction — имитация JSON, сохранённого более новой версией приложения.
        let mutatedJSON = json.replacingOccurrences(of: "cancelRecording", with: "futureAction")
        guard let mutatedData = mutatedJSON.data(using: .utf8) else {
            Issue.record("не удалось получить данные из подменённого JSON")
            return
        }

        let decoded = try JSONDecoder().decode(ShortcutBindings.self, from: mutatedData)

        #expect(decoded.bindings.count == 1)
        #expect(decoded.bindings[.toggleRecording] == .modifier(keyCode: HotkeyKeyCode.rightCommand))
        #expect(decoded.bindings[.cancelRecording] == nil)
    }

    /// AC16 (REV-62): набор, сохранённый версией с шестым действием `translateDictation`, обязан
    /// читаться версией, где его нет, — все пять прежних назначений на месте. Тест выше
    /// проверяет механизм на двух назначениях; этот — ровно сценарий из спеки на всех шести.
    @Test("AC16: шестое действие незнакомо старой версии — остальные пять назначений сохранены")
    func sixthActionUnknownToOlderVersionKeepsTheOtherFive() throws {
        let known: [ShortcutAction: ShortcutTrigger] = [
            .toggleRecording: .modifier(keyCode: HotkeyKeyCode.rightCommand),
            .cancelRecording: .combination(keyCode: HotkeyKeyCode.escape, modifiers: 0),
            .pushToTalk: .modifier(keyCode: HotkeyKeyCode.rightOption),
            .mouse: .mouseButton(number: 3),
            .callRecording: .combination(keyCode: 9, modifiers: 1 << 20)
        ]
        var all = known
        all[.translateDictation] = .combination(keyCode: 17, modifiers: 1 << 20)
        let data = try JSONEncoder().encode(ShortcutBindings(bindings: all))
        let json = try #require(String(data: data, encoding: .utf8))
        // «Старая версия» не знает `translateDictation` — для её декодера это неизвестная строка.
        let olderJSON = json.replacingOccurrences(of: "translateDictation", with: "futureAction")

        let decoded = try JSONDecoder().decode(ShortcutBindings.self, from: Data(olderJSON.utf8))

        #expect(decoded.bindings.count == 5)
        for (action, trigger) in known {
            #expect(decoded.bindings[action] == trigger, "назначение \(action) обязано сохраниться")
        }
        #expect(decoded.bindings[.translateDictation] == nil)
    }

    @Test("ShortcutTiming.tapWindow равен 300 мс")
    func tapWindowValue() {
        #expect(ShortcutTiming.tapWindow == 0.3)
    }

    @Test("комбинация на слоте перевода диктовки не переживает Secure Input — новый слот не особый случай")
    func translateDictationCombinationDoesNotSurviveSecureInput() {
        // `survivesSecureInput` судит по форме триггера (`.combination`), а не по тому, какое
        // это действие — шестой слот обязан подчиняться тому же правилу, что и первые пять,
        // без нового ветвления под конкретный rawValue.
        let bindings = ShortcutBindings(bindings: [
            .translateDictation: .combination(keyCode: 45, modifiers: 0x40000)
        ])

        #expect(!bindings.survivesSecureInput)
    }
}
