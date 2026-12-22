//
//  SecureInputMonitorTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты чистой части слоя Secure Input: порог устойчивости как функция от последовательности
/// замеров и формирование текста объяснения. Живой `IsSecureEventInputEnabled()` и чтение
/// IORegistry здесь не участвуют — они проверяются вручную (plan.md, задача 18, пункт Manual).
@Suite("Secure Input (SecureInputStabilityTracker / SecureInputExplanation)")
struct SecureInputMonitorTests {
    // MARK: - Порог устойчивости

    @Test("короткое включение при вводе пароля не даёт ложного срабатывания")
    func briefActivationIsIgnored() {
        var tracker = SecureInputStabilityTracker()

        #expect(tracker.observe(enabled: true, blamedProcess: "Safari", at: 0) == nil)
        #expect(tracker.observe(enabled: true, blamedProcess: "Safari", at: 1) == nil)
        #expect(tracker.observe(enabled: false, blamedProcess: nil, at: 2) == nil)
        #expect(tracker.state == .inactive)
    }

    @Test("устойчивое включение переводит состояние в active с именем виновника")
    func sustainedActivationIsReported() {
        var tracker = SecureInputStabilityTracker()

        _ = tracker.observe(enabled: true, blamedProcess: "1Password", at: 0)
        _ = tracker.observe(enabled: true, blamedProcess: "1Password", at: 1)
        let change = tracker.observe(enabled: true, blamedProcess: "1Password", at: 3)

        #expect(change == .active(blamedProcess: "1Password"))
        #expect(tracker.state == .active(blamedProcess: "1Password"))
    }

    @Test("повторные замеры в уже установившемся состоянии не порождают новых уведомлений")
    func steadyStateIsSilent() {
        var tracker = SecureInputStabilityTracker()
        _ = tracker.observe(enabled: true, blamedProcess: "loginwindow", at: 0)
        _ = tracker.observe(enabled: true, blamedProcess: "loginwindow", at: 3)

        #expect(tracker.observe(enabled: true, blamedProcess: "loginwindow", at: 4) == nil)
        #expect(tracker.observe(enabled: true, blamedProcess: "loginwindow", at: 10) == nil)
    }

    @Test("выключение тоже проходит через порог, а не срабатывает мгновенно")
    func deactivationAlsoNeedsThreshold() {
        var tracker = SecureInputStabilityTracker()
        _ = tracker.observe(enabled: true, blamedProcess: "loginwindow", at: 0)
        _ = tracker.observe(enabled: true, blamedProcess: "loginwindow", at: 3)

        #expect(tracker.observe(enabled: false, blamedProcess: nil, at: 4) == nil)
        #expect(tracker.state == .active(blamedProcess: "loginwindow"))

        let change = tracker.observe(enabled: false, blamedProcess: nil, at: 7.5)
        #expect(change == .inactive)
    }

    @Test("мигание туда-сюда сбрасывает выдержку и не приводит к смене состояния")
    func flappingResetsTheThreshold() {
        var tracker = SecureInputStabilityTracker()

        _ = tracker.observe(enabled: true, blamedProcess: "Chrome", at: 0)
        _ = tracker.observe(enabled: false, blamedProcess: nil, at: 1)
        _ = tracker.observe(enabled: true, blamedProcess: "Chrome", at: 2)
        let change = tracker.observe(enabled: true, blamedProcess: "Chrome", at: 4)

        #expect(change == nil, "выдержка началась заново в момент 2, а к моменту 4 не истекла")
        #expect(tracker.state == .inactive)
    }

    @Test("виновник, определившийся позже начала выдержки, попадает в итоговое состояние")
    func lateBlameIsPickedUp() {
        var tracker = SecureInputStabilityTracker()

        _ = tracker.observe(enabled: true, blamedProcess: nil, at: 0)
        _ = tracker.observe(enabled: true, blamedProcess: "Terminal", at: 1)
        let change = tracker.observe(enabled: true, blamedProcess: "Terminal", at: 3)

        #expect(change == .active(blamedProcess: "Terminal"))
    }

    @Test("состояние active без опознанного виновника допустимо — молчания быть не должно")
    func activationWithoutBlameIsStillReported() {
        var tracker = SecureInputStabilityTracker()

        _ = tracker.observe(enabled: true, blamedProcess: nil, at: 0)
        let change = tracker.observe(enabled: true, blamedProcess: nil, at: 3)

        #expect(change == .active(blamedProcess: nil))
    }

    // MARK: - Текст объяснения

    @Test("в неактивном состоянии объяснять нечего")
    func noExplanationWhenInactive() {
        #expect(SecureInputExplanation.text(for: .inactive, shortcutsSurviveSecureInput: true) == nil)
    }

    @Test("текст называет виновника, когда тот известен")
    func explanationNamesTheCulprit() {
        let text = SecureInputExplanation.text(
            for: .active(blamedProcess: "1Password"),
            shortcutsSurviveSecureInput: false
        )

        #expect(text?.contains("1Password") == true)
    }

    @Test("без опознанного виновника текст всё равно выдаётся")
    func explanationWithoutCulpritIsStillProduced() {
        let text = SecureInputExplanation.text(for: .active(blamedProcess: nil), shortcutsSurviveSecureInput: false)

        #expect(text?.isEmpty == false)
    }

    @Test("для модификаторного хоткея текст сообщает, что диктовка продолжает работать")
    func modifierHotkeyExplanationSaysDictationStillWorks() {
        let text = SecureInputExplanation.text(
            for: .active(blamedProcess: "loginwindow"),
            shortcutsSurviveSecureInput: true
        )

        #expect(text?.contains("still starts") == true)
        #expect(text?.contains("Esc") == true, "отмена по Esc — ровно то, что перестаёт работать")
    }

    @Test("для не-модификаторного хоткея текст предлагает выход, а не констатирует отказ")
    func nonModifierHotkeyExplanationOffersAWayOut() {
        let text = SecureInputExplanation.text(
            for: .active(blamedProcess: "loginwindow"),
            shortcutsSurviveSecureInput: false
        )

        #expect(text?.contains("cannot fire") == true)
        #expect(text?.contains("modifier") == true)
    }

    // MARK: - Переживают ли назначения Secure Input

    @Test("набор только из модификаторов и кнопок мыши переживает Secure Input")
    func modifierAndMouseOnlyBindingsSurvive() {
        let bindings = ShortcutBindings(bindings: [
            .toggleRecording: .modifier(keyCode: HotkeyKeyCode.rightCommand),
            .mouse: .mouseButton(number: 4)
        ])

        #expect(bindings.survivesSecureInput)
    }

    @Test("набор с комбинацией клавиш не переживает Secure Input")
    func combinationBindingsDoNotSurvive() {
        let bindings = ShortcutBindings(bindings: [
            .toggleRecording: .modifier(keyCode: HotkeyKeyCode.rightCommand),
            .pushToTalk: .combination(keyCode: HotkeyKeyCode.function, modifiers: 0)
        ])

        #expect(!bindings.survivesSecureInput)
    }

    @Test("пустой набор переживает Secure Input — ломаться нечему")
    func emptyBindingsSurvive() {
        let bindings = ShortcutBindings(bindings: [:])

        #expect(bindings.survivesSecureInput)
    }
}
