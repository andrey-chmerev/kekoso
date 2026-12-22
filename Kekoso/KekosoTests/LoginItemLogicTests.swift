//
//  LoginItemLogicTests.swift
//  KekosoTests
//

import ServiceManagement
import Testing
@testable import Kekoso

@Suite("Автозапуск при входе (LoginItemLogic)")
struct LoginItemLogicTests {
    @Test("включённым переключатель считается только при .enabled")
    func onlyEnabledCountsAsOn() {
        #expect(LoginItemLogic.isEnabled(for: .enabled))
    }

    @Test("«зарегистрировано, но человек выключил в System Settings» — это выключено")
    func requiresApprovalIsOff() {
        // `.requiresApproval` значит, что при следующем входе приложение не запустится:
        // показывать переключатель включённым в этом состоянии — врать человеку.
        #expect(!LoginItemLogic.isEnabled(for: .requiresApproval))
    }

    @Test("незарегистрированное и ненайденное — выключено")
    func notRegisteredIsOff() {
        #expect(!LoginItemLogic.isEnabled(for: .notRegistered))
        #expect(!LoginItemLogic.isEnabled(for: .notFound))
    }

    @Test("объяснение отказа называет действие, а не код ошибки")
    func failureExplanationTellsWhatToDo() {
        let text = LoginItemLogic.failureExplanation

        #expect(text.contains("System Settings"))
        #expect(text.contains("Login Items"))
        #expect(!text.isEmpty)
    }
}
