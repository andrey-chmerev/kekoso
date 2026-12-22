//
//  YouTubeAvailabilityTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso

/// Проверяет единственный шов сборки Setapp (R21) — `YouTubeAvailability.isEnabled`.
///
/// Обычная сборка (Debug/Release, без `SETAPP` в `SWIFT_ACTIVE_COMPILATION_CONDITIONS`)
/// обязана видеть YouTube-ветку включённой — иначе выключение по флагу Setapp оказалось бы
/// применено не только к сборке Setapp, но и к обычной (AC22).
@Suite("Доступность YouTube-ветки (YouTubeAvailability)")
struct YouTubeAvailabilityTests {
    @Test("isEnabled истинен в обычной сборке — SETAPP не задан")
    func isEnabledInOrdinaryBuild() {
        #expect(YouTubeAvailability.isEnabled == true)
    }
}
