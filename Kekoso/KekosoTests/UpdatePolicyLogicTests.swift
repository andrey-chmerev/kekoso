//
//  UpdatePolicyLogicTests.swift
//  KekosoTests
//

@testable import Kekoso
import Testing

@Suite("Политика окна обновления")
struct UpdatePolicyLogicTests {
    @Test("без открытых окон политику надо поднимать до .regular")
    func needsRegularWhenNoWindowOpen() {
        #expect(UpdatePolicyLogic.needsRegularPolicy(hasOpenWindow: false))
    }

    @Test("при открытом окне политика уже .regular — поднимать нечего")
    func doesNotNeedRegularWhenWindowOpen() {
        #expect(!UpdatePolicyLogic.needsRegularPolicy(hasOpenWindow: true))
    }

    @Test("после закрытия окна обновления иконка в Dock убирается, если других окон нет")
    func restoresAccessoryWhenNothingLeftOpen() {
        #expect(UpdatePolicyLogic.shouldRestoreAccessory(hasOpenWindow: false))
    }

    @Test("пока открыто хотя бы одно окно приложения, иконку в Dock гасить нельзя")
    func keepsDockIconWhileAnotherWindowIsOpen() {
        #expect(!UpdatePolicyLogic.shouldRestoreAccessory(hasOpenWindow: true))
    }
}
