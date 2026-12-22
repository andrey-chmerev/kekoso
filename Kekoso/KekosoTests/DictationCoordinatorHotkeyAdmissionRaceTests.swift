//
//  DictationCoordinatorHotkeyAdmissionRaceTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Продолжение `DictationCoordinatorHotkeyAdmissionTests` в отдельном файле —
/// `DictationCoordinatorTests.swift` стоит у лимита `file_length`.
extension DictationCoordinatorHotkeyAdmissionTests {
    /// REV-51/REV-56: между синхронным `true` из `onPressStart` и запуском `Task` главный поток
    /// успевает выполнить `beginEngineSwap()` по клику «Make active». Сессия занимается в том же
    /// кадре, что и ответ монитору, поэтому смена модели отказывает сама — а не запись стартует
    /// поверх выгруженного движка и не автомат сочетаний остаётся с «фантомной» сессией.
    @Test("принятый старт занимает сессию синхронно: смена модели до запуска Task отказывает")
    func admittedStartClaimsSessionBeforeEngineSwapCanBegin() async throws {
        let rig = Rig()
        rig.engine.transcriptToReturn = Transcript(text: "привет")
        try rig.coordinator.start()

        let accepted = rig.hotkey.pressStart(.toggleRecording)
        #expect(accepted)
        // Клик «Make active» успел раньше, чем `Task` со `startCapture(session:)`.
        #expect(!rig.coordinator.beginEngineSwap(), "сессия уже занята — смена модели обязана отказать")
        #expect(rig.coordinator.activeSession != nil)
        #expect(rig.appState.recordingState == .recording)

        for _ in 0..<200 where rig.capture.startCallCount == 0 {
            await Task.yield()
        }
        #expect(rig.capture.startCallCount == 1, "захват открывается для занятой сессии")

        await rig.coordinator.finishRecording()
    }
}
