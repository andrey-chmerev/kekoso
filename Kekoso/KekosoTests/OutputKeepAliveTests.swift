//
//  OutputKeepAliveTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты сигнала, без которого запись созвона не начинается вовсе.
///
/// Замерено на живом железе 2026-08-30: process tap не отдаёт ни одного буфера, пока на выводе
/// тишина, а микрофон сидит в том же агрегате и молчит вместе с ним. Здесь проверяется то
/// единственное, что можно проверить без звуковой карты: сигнал обязан быть **ненулевым**
/// (иначе он не разбудит тап) и при этом неслышимым.
@Suite("Сигнал пробуждения тапа (OutputKeepAliveLogic)")
struct OutputKeepAliveTests {
    @Test("Сигнал не нулевой — цифровая тишина тап не будит")
    func signalIsNotSilence() {
        let samples = OutputKeepAliveLogic.samples(frameCount: 480, sampleRate: 48_000)

        #expect(samples.count == 480)
        #expect(samples.contains { $0 != 0 })
    }

    @Test("И при этом неслышимый: пик не выше −80 дБ")
    func signalIsInaudible() {
        let samples = OutputKeepAliveLogic.samples(frameCount: 4800, sampleRate: 48_000)
        let peak = samples.map(abs).max() ?? 0

        #expect(peak <= OutputKeepAliveLogic.amplitude + 0.000001)
        #expect(OutputKeepAliveLogic.amplitude <= 0.0002)
    }

    @Test("Период сигнала соответствует заявленной частоте")
    func signalHasTheStatedFrequency() {
        let sampleRate = 48_000.0
        let samples = OutputKeepAliveLogic.samples(frameCount: 480, sampleRate: sampleRate)

        // За 480 кадров при 48 кГц проходит десять периодов килогерцового тона — то есть десять
        // переходов через ноль в одну сторону.
        var risingCrossings = 0
        for index in 1..<samples.count where samples[index - 1] <= 0 && samples[index] > 0 {
            risingCrossings += 1
        }
        #expect(risingCrossings == 10)
    }

    @Test("Негодные параметры не дают мусора — сигнала просто нет")
    func invalidParametersGiveNothing() {
        #expect(OutputKeepAliveLogic.samples(frameCount: 0, sampleRate: 48_000).isEmpty)
        #expect(OutputKeepAliveLogic.samples(frameCount: 480, sampleRate: 0).isEmpty)
    }
}

/// Тесты обещания «звуков Kekoso в записи созвона нет».
///
/// Раньше его держало исключение собственного процесса из тапа, и оно же не давало записи
/// начаться. Теперь обещание держит тишина самого приложения — и её обязан кто-то проверять.
@MainActor
@Suite("Звук, замолкающий на время записи созвона")
struct CallAwareSoundEffectPlayerTests {
    private final class SpyPlayer: SoundEffectPlaying {
        private(set) var played: [SoundEffectCue] = []
        func play(_ cue: SoundEffectCue) { played.append(cue) }
    }

    @Test("Вне записи созвона звук идёт как обычно")
    func playsWhenNotRecording() {
        let spy = SpyPlayer()
        let player = CallAwareSoundEffectPlayer(wrapped: spy)

        player.play(.start)

        #expect(spy.played == [.start])
    }

    @Test("Во время записи созвона приложение молчит — иначе сигнал попал бы в запись")
    func silentWhileRecordingACall() {
        let spy = SpyPlayer()
        let player = CallAwareSoundEffectPlayer(wrapped: spy)
        player.isCallRecording = { true }

        player.play(.start)
        player.play(.stop)

        #expect(spy.played.isEmpty)
    }

    @Test("По окончании записи звук возвращается")
    func soundReturnsAfterTheCall() {
        let spy = SpyPlayer()
        let player = CallAwareSoundEffectPlayer(wrapped: spy)
        var recording = true
        player.isCallRecording = { recording }

        player.play(.start)
        recording = false
        player.play(.stop)

        #expect(spy.played == [.stop])
    }
}
