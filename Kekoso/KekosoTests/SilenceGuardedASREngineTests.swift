//
//  SilenceGuardedASREngineTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты обёртки, которая вычёркивает из ответа движка выдуманное на тишине.
///
/// Обёртка тонкая, и проверяется у неё ровно две вещи: что отсев действительно применяется к
/// живому ответу движка и что всё остальное она пропускает через себя не вмешиваясь — движок
/// под ней обязан остаться тем же движком.
@Suite("Движок под защитой от тишины (SilenceGuardedASREngine)")
struct SilenceGuardedASREngineTests {
    /// Движок-заглушка: отвечает заранее заданной расшифровкой и считает вызовы.
    private final class StubEngine: ASREngine, @unchecked Sendable {
        let transcript: Transcript
        private(set) var prepareCalls = 0
        private(set) var unloadCalls = 0
        var isReady = false

        init(transcript: Transcript) {
            self.transcript = transcript
        }

        func prepare() async throws { prepareCalls += 1 }
        func transcribe(_ samples: [Float], language: ASRLanguage?) async throws -> Transcript { transcript }
        func unload() async { unloadCalls += 1 }
    }

    /// Секунда речи, за которой секунда цифровой тишины, — форма записи, на которой модель и
    /// дописывает выдуманное.
    private var speechThenSilence: [Float] {
        let sampleRate = Int(AudioCaptureLogic.targetSampleRate)
        return (0..<sampleRate).map { _ in Float(0.3) } + [Float](repeating: 0, count: sampleRate)
    }

    @Test("Реплика, выдуманная на тишине, до вызывающего не доходит")
    func hallucinationIsRemoved() async throws {
        let engine = SilenceGuardedASREngine(StubEngine(transcript: Transcript(
            text: "Привет. Субтитры сделал DimaTorzok",
            segments: [
                Segment(text: "Привет.", startTime: 0.2, endTime: 0.8),
                Segment(text: " Субтитры сделал DimaTorzok", startTime: 1.2, endTime: 1.9)
            ]
        )))

        let transcript = try await engine.transcribe(speechThenSilence, language: nil)

        #expect(transcript.text == "Привет.")
        #expect(transcript.segments.count == 1)
    }

    @Test("Речь на своём месте проходит нетронутой")
    func realSpeechSurvives() async throws {
        let original = Transcript(
            text: "Привет.",
            segments: [Segment(text: "Привет.", startTime: 0.2, endTime: 0.8)]
        )
        let engine = SilenceGuardedASREngine(StubEngine(transcript: original))

        #expect(try await engine.transcribe(speechThenSilence, language: nil) == original)
    }

    @Test("Готовность, прогрев и выгрузка уходят движку под обёрткой без изменений")
    func lifecycleIsForwarded() async throws {
        let stub = StubEngine(transcript: Transcript(text: ""))
        let engine = SilenceGuardedASREngine(stub)

        #expect(engine.isReady == false)
        stub.isReady = true
        #expect(engine.isReady == true)

        try await engine.prepare()
        await engine.unload()

        #expect(stub.prepareCalls == 1)
        #expect(stub.unloadCalls == 1)
    }
}
