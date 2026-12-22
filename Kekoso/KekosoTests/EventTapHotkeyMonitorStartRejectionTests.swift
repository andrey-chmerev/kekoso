//
//  EventTapHotkeyMonitorStartRejectionTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Отказ координатора от старта не должен оставлять автомат уверенным, что запись идёт
/// (REV-19). Тесты бьют в `perform(_:at:)` напрямую, без живого `CGEventTap` (`start()` не
/// зовётся) — тем же приёмом, что `AppEnvironmentRecordingControlTests` проверяет
/// `configure(bindings:)` на настоящем мониторе.
@MainActor
@Suite("Отказ хоткея от фантомной сессии (REV-19)")
struct EventTapHotkeyMonitorStartRejectionTests {
    @Test("отклонённый старт откатывает автомат — следующее нажатие снова .start, а не .end")
    func rejectedStartRollsBackPhantomSession() {
        let monitor = EventTapHotkeyMonitor(bindings: .default)
        var startCalls: [ShortcutAction] = []
        var endCallCount = 0
        monitor.onPressStart = { action in
            startCalls.append(action)
            return false
        }
        monitor.onPressEnd = { endCallCount += 1 }

        let firstPress = monitor.perform(.key(action: .toggleRecording, isPressed: true), at: 0)
        #expect(firstPress.consumesEvent, "клавиша наша — событие съедается даже при отказе")
        #expect(startCalls == [.toggleRecording])

        // Если бы `ShortcutStateMachine` не откатилась, это нажатие читалось бы как отпускание
        // сессии, которой координатор не открывал (`.end` вместо `.start`), и терялось бы.
        let secondPress = monitor.perform(.key(action: .toggleRecording, isPressed: true), at: 1)
        #expect(secondPress.consumesEvent)
        #expect(startCalls == [.toggleRecording, .toggleRecording], "второе нажатие обязано снова быть стартом")
        #expect(endCallCount == 0, "onPressEnd не должен звонить — координатор сессию не открывал")
    }

    @Test("принятый старт не откатывается — отпускание завершает сессию как обычно")
    func acceptedStartLeavesSessionRunning() {
        let monitor = EventTapHotkeyMonitor(bindings: .default)
        var endCallCount = 0
        monitor.onPressStart = { _ in true }
        monitor.onPressEnd = { endCallCount += 1 }

        _ = monitor.perform(.key(action: .toggleRecording, isPressed: true), at: 0)
        _ = monitor.perform(.key(action: .toggleRecording, isPressed: true), at: 1)

        #expect(endCallCount == 1, "второе нажатие обязано завершить сессию, начатую первым")
    }

    @Test("отсутствующий onPressStart ведёт себя как принятый старт")
    func missingCallbackBehavesAsAccepted() {
        let monitor = EventTapHotkeyMonitor(bindings: .default)
        var endCallCount = 0
        monitor.onPressEnd = { endCallCount += 1 }

        _ = monitor.perform(.key(action: .toggleRecording, isPressed: true), at: 0)
        _ = monitor.perform(.key(action: .toggleRecording, isPressed: true), at: 1)

        #expect(endCallCount == 1)
    }
}
