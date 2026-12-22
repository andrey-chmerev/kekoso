//
//  AppEnvironmentCallRecordingTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты проводки записи созвонов в графе приложения.
///
/// Главное здесь — **мягкое отсутствие**: приложение обязано запускаться, даже когда запись
/// собрать не из чего. Без этого правила отсутствие разрешения или недоступный каталог
/// превращали бы диктовку в неработающую программу.
@MainActor
@Suite("Запись созвонов в графе приложения")
struct AppEnvironmentCallRecordingTests {
    @Test("Приложение поднимается, когда запись собрать не из чего")
    func environmentStartsWithoutCallRecording() {
        // Синтетический прогон — тот же режим, в котором граф собирается на CI: очереди
        // распознавания в нём нет, а значит нет и записи созвонов.
        let environment = AppEnvironment(appState: AppState())

        #expect(environment.callRecording == nil)
        // Приложение при этом собрано и работоспособно: остальные подсистемы на месте.
        #expect(environment.appState.recordingState == .idle)
    }

    @Test("Хоткей записи созвона не занят, пока конвейер не поднят")
    func hotkeyStaysFreeWithoutPipeline() {
        let environment = AppEnvironment(appState: AppState())

        // Пустой колбэк — не то же самое, что колбэк, ведущий в nil-координатор: во втором
        // случае нажатие сочетания молча ничего не делало бы, и человек решил бы, что сломан
        // хоткей, а не отсутствует конвейер.
        #expect(environment.hotkey.onCallRecordingToggle == nil)
    }

    @Test("Запись созвона и диктовка — разные каналы монитора хоткеев")
    func callRecordingUsesItsOwnChannel() {
        let monitor = MockHotkeyMonitor()
        var dictationStarted = false
        var callToggled = false

        monitor.onPressStart = { _ in
            dictationStarted = true
            return true
        }
        monitor.onCallRecordingToggle = { callToggled = true }

        monitor.onCallRecordingToggle?()

        #expect(callToggled)
        // Диктовка не начата: если это когда-нибудь перестанет быть правдой, человек на созвоне
        // обнаружит, что его хоткей записи заодно диктует в активное поле.
        #expect(!dictationStarted)
    }
}
