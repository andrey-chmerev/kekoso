//
//  KekosoTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso

@Suite("Тестовая цель")
struct KekosoTests {
    /// Smoke-тест обвязки: `@testable import Kekoso` разрешается, и тестовая цель
    /// действительно слинкована с модулем приложения. Если он падает — сломана
    /// конфигурация цели, а не логика приложения.
    @Test("модуль Kekoso слинкован с тестовой целью")
    func moduleIsLinked() {
        #expect(String(describing: KekosoApp.self) == "KekosoApp")
    }
}
