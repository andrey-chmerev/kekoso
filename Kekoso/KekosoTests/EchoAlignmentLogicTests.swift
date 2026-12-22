//
//  EchoAlignmentLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты поиска задержки эха.
///
/// Главное здесь — не точность найденной задержки, а **правильный отказ**: сказать «эхо есть» там,
/// где его нет, дороже, чем не найти его. Ненайденное эхо оставляет запись как была (и его всё
/// ещё отсеивает `CallTranscriptMergeLogic` по тексту), а выдуманное запускает вычитание из
/// чистого голоса.
@Suite("Поиск задержки эха (EchoAlignmentLogic)")
struct EchoAlignmentLogicTests {
    private let sampleRate = 16000.0

    @Test("Задержка эха находится с точностью до шага огибающей")
    func delayIsFound() throws {
        let system = EchoTestSignals.speech(seconds: 4, sampleRate: sampleRate)
        let expected = 480 // 30 мс — типичный путь «динамик → воздух → микрофон»
        let microphone = EchoTestSignals.mixed(
            EchoTestSignals.echo(of: system, delay: expected, gain: 0.5),
            EchoTestSignals.speech(seconds: 4, sampleRate: sampleRate, variant: 2)
        )

        let found = try #require(EchoAlignmentLogic.delay(
            microphone: microphone,
            reference: system,
            sampleRate: sampleRate
        ))

        // Шаг огибающей — 10 мс, то есть 160 сэмплов; попасть точнее она не может по построению.
        #expect(abs(found - expected) <= 160)
    }

    @Test("Нулевая задержка тоже находится — это не «эха нет»")
    func zeroDelayIsFound() throws {
        let system = EchoTestSignals.speech(seconds: 4, sampleRate: sampleRate)
        let microphone = EchoTestSignals.echo(of: system, delay: 0, gain: 0.6)

        let found = try #require(EchoAlignmentLogic.delay(
            microphone: microphone,
            reference: system,
            sampleRate: sampleRate
        ))

        #expect(found <= 160)
    }

    @Test("В наушниках эхо не находится — дорожки независимы")
    func headphonesLeaveNoEcho() {
        let system = EchoTestSignals.speech(seconds: 4, sampleRate: sampleRate)
        let microphone = EchoTestSignals.speech(seconds: 4, sampleRate: sampleRate, variant: 3)

        #expect(EchoAlignmentLogic.delay(
            microphone: microphone,
            reference: system,
            sampleRate: sampleRate
        ) == nil)
    }

    @Test("Тишина в системной дорожке эхом не считается")
    func silentReferenceGivesNothing() {
        let microphone = EchoTestSignals.speech(seconds: 4, sampleRate: sampleRate)
        let silence = [Float](repeating: 0, count: microphone.count)

        #expect(EchoAlignmentLogic.delay(
            microphone: microphone,
            reference: silence,
            sampleRate: sampleRate
        ) == nil)
    }

    @Test("Слишком короткая запись не даёт вывода — совпадению неоткуда стать значимым")
    func shortRecordingIsRefused() {
        let system = EchoTestSignals.speech(seconds: 1, sampleRate: sampleRate)
        let microphone = EchoTestSignals.echo(of: system, delay: 320, gain: 0.5)

        #expect(EchoAlignmentLogic.delay(
            microphone: microphone,
            reference: system,
            sampleRate: sampleRate
        ) == nil)
    }

    @Test("Пустые дорожки и нулевая частота отказ, а не падение")
    func degenerateInputsAreHandled() {
        #expect(EchoAlignmentLogic.delay(microphone: [], reference: [], sampleRate: sampleRate) == nil)
        #expect(EchoAlignmentLogic.delay(microphone: [1, 2], reference: [1, 2], sampleRate: 0) == nil)
    }

    @Test("Огибающая центрирована — иначе любые две дорожки со звуком коррелировали бы")
    func envelopeIsCentred() {
        let signal = EchoTestSignals.speech(seconds: 3, sampleRate: sampleRate)
        let envelope = EchoAlignmentLogic.envelope(of: signal, sampleRate: sampleRate)

        #expect(!envelope.isEmpty)
        let mean = envelope.reduce(0, +) / Double(envelope.count)
        #expect(abs(mean) < 1e-9)
    }
}
