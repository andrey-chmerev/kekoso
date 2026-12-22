//
//  AppStateTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso

@MainActor
@Suite("Состояние оболочки приложения (AppState)")
struct AppStateTests {
    @Test("по умолчанию состояние — простой")
    func defaultStateIsIdle() {
        let state = AppState()

        #expect(state.recordingState == .idle)
    }

    /// Иконку строки меню теперь описывает `MenuBarIconLogic`, а не `AppState`: состояние
    /// приложения не должно знать, какой картинкой его рисуют. Здесь остаётся то, за что
    /// отвечает само состояние — что смена фазы вообще доходит до иконки.
    @Test("смена фазы меняет тон иконки меню-бара")
    func recordingStateReachesTheMenuBarIcon() {
        let state = AppState()
        #expect(MenuBarIconLogic.tint(for: state.recordingState) == .template)

        state.recordingState = .recording
        #expect(MenuBarIconLogic.tint(for: state.recordingState) == .recording)

        state.recordingState = .processing
        #expect(MenuBarIconLogic.tint(for: state.recordingState) == .processing)
    }

    @Test("нет открытых окон сразу после создания")
    func noOpenWindowsInitially() {
        let state = AppState()

        #expect(state.hasOpenWindow == false)
        #expect(state.openWindows.isEmpty)
    }

    @Test("открытие окна отражается в hasOpenWindow и наборе открытых окон")
    func windowOpenedTracksState() {
        let state = AppState()

        state.windowOpened(.main)

        #expect(state.hasOpenWindow == true)
        #expect(state.openWindows.contains(.main))
    }

    @Test("закрытие последнего окна возвращает hasOpenWindow в false")
    func windowClosedClearsState() {
        let state = AppState()
        state.windowOpened(.onboarding)

        state.windowClosed(.onboarding)

        #expect(state.hasOpenWindow == false)
        #expect(state.openWindows.isEmpty)
    }

    @Test("закрытие одного окна не сбрасывает hasOpenWindow, если открыто другое")
    func closingOneWindowKeepsOthersTracked() {
        let state = AppState()
        state.windowOpened(.main)
        state.windowOpened(.onboarding)

        state.windowClosed(.onboarding)

        #expect(state.hasOpenWindow == true)
        #expect(state.openWindows == [.main])
    }

    @Test("повторное открытие того же окна не создаёт дубликатов")
    func openingSameWindowTwiceIsIdempotent() {
        let state = AppState()

        state.windowOpened(.main)
        state.windowOpened(.main)

        #expect(state.openWindows == [.main])
    }

    @Test("по умолчанию нет ошибки для показа пользователю")
    func noErrorInitially() {
        let state = AppState()

        #expect(state.lastError == nil)
    }

    @Test("установленная ошибка сохраняется до явной очистки")
    func errorPersistsUntilCleared() {
        let state = AppState()

        state.lastError = "Microphone access denied"
        #expect(state.lastError == "Microphone access denied")

        state.lastError = nil
        #expect(state.lastError == nil)
    }

    @Test("уровень сигнала по умолчанию нулевой")
    func signalLevelDefaultsToZero() {
        let state = AppState()

        #expect(state.signalLevel == 0)
    }
}
