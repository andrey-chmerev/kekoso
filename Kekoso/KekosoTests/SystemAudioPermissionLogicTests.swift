//
//  SystemAudioPermissionLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты единственного доступного способа заподозрить, что разрешения на запись системного
/// звука нет: буферы идут, но в них только нули. Спросить об этом систему нечем, поэтому важна
/// осторожность решения — ложная тревога у молчащего созвона хуже, чем запоздалая подсказка.
///
/// Результаты `note`/`noteElapsed` присваиваются переменной до `#expect`: макрос не принимает
/// вызов `mutating`-метода внутри своего выражения.
@Suite("Подозрение на отсутствие разрешения (SystemAudioSilenceWatch)")
struct SystemAudioPermissionLogicTests {
    private let window = SystemAudioSilenceWatch.silenceWindow

    @Test("Тишина короче окна поводом не считается")
    func silenceShorterThanWindowIsNotSuspicious() {
        var watch = SystemAudioSilenceWatch()
        let atStart = watch.note(containsSignal: false, elapsed: 0)
        let justBefore = watch.note(containsSignal: false, elapsed: window - 0.1)

        #expect(atStart == .none)
        #expect(justBefore == .none)
    }

    @Test("Тишина длиннее окна поднимает подсказку ровно один раз")
    func silenceLongerThanWindowWarnsOnce() {
        var watch = SystemAudioSilenceWatch()
        let first = watch.note(containsSignal: false, elapsed: window)
        let second = watch.note(containsSignal: false, elapsed: window + 5)
        let third = watch.note(containsSignal: false, elapsed: window + 60)

        #expect(first == .warn)
        #expect(second == .none)
        #expect(third == .none)
    }

    @Test("Один живой сэмпл снимает подозрение навсегда — даже если потом все молчат")
    func anySignalClosesTheQuestionForGood() {
        var watch = SystemAudioSilenceWatch()
        let onSignal = watch.note(containsSignal: true, elapsed: 1)
        let heard = watch.hasHeardSignal
        let afterLongSilence = watch.note(containsSignal: false, elapsed: window + 120)

        #expect(onSignal == .none)
        #expect(heard)
        #expect(afterLongSilence == .none)
    }

    @Test("Звук, пошедший после предупреждения, снимает его — и второй раз не предупреждает")
    func signalAfterWarningClearsIt() {
        // Типичный сценарий первой записи: человек выдаёт разрешение в ответ на системный запрос
        // уже во время записи. Подсказка к этому моменту показана, и оставить её висеть значило
        // бы уверять его, что звука нет, ровно тогда, когда он появился.
        var watch = SystemAudioSilenceWatch()
        let warned = watch.note(containsSignal: false, elapsed: window)
        let onSignal = watch.note(containsSignal: true, elapsed: window + 1)
        let silentAgain = watch.note(containsSignal: false, elapsed: window + 30)
        let signalAgain = watch.note(containsSignal: true, elapsed: window + 31)

        #expect(warned == .warn)
        #expect(onSignal == .clearWarning)
        #expect(silentAgain == .none)
        // Второй раз снимать нечего — подсказки на экране уже нет.
        #expect(signalAgain == .none)
    }

    @Test("Отсутствие буферов вовсе — тот же симптом: решение приходит по времени")
    func noBuffersAtAllStillWarns() {
        var watch = SystemAudioSilenceWatch()
        let early = watch.noteElapsed(1)
        let atWindow = watch.noteElapsed(window)
        let after = watch.noteElapsed(window + 1)

        #expect(early == .none)
        #expect(atWindow == .warn)
        #expect(after == .none)
    }

    @Test("Окно отсчитывается от начала записи, а не от первого буфера")
    func windowIsMeasuredFromRecordingStart() {
        // Первый буфер пришёл поздно — но время считается снаружи, от старта, поэтому решение
        // принимается сразу, а не спустя ещё десять секунд.
        var watch = SystemAudioSilenceWatch()
        let warned = watch.note(containsSignal: false, elapsed: window + 30)

        #expect(warned == .warn)
    }
}
