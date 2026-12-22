//
//  SilenceGuardedASREngine.swift
//  Kekoso
//

import Foundation

/// Движок распознавания, из ответов которого вычеркнуто выдуманное на тишине.
///
/// **Почему обёртка, а не проверка у вызывающего.** На файловом пути отсев стоит в
/// `ActiveModelFileTranscriber` — общей точке, через которую проходят все файлы, ссылки и
/// дорожки созвонов. У диктовки такой точки не было: `AppEnvironment` держит `ASREngine`
/// напрямую, и проверка легла бы в `DictationCoordinator`, то есть мимо всех остальных, кто
/// зовёт движок (экран проверки микрофона, проба на онбординге). Обёртка ставит её туда же,
/// где живёт сам движок, — в фабрику, — и работает для всех сразу.
///
/// Что именно вычёркивается и почему это безопасно — в `HallucinatedSegmentLogic`.
nonisolated final class SilenceGuardedASREngine: ASREngine {
    private let wrapped: ASREngine

    init(_ wrapped: ASREngine) {
        self.wrapped = wrapped
    }

    var isReady: Bool { wrapped.isReady }

    func prepare() async throws {
        try await wrapped.prepare()
    }

    func transcribe(_ samples: [Float], language: ASRLanguage?) async throws -> Transcript {
        let loudness = AudioLoudnessMap.make(
            samples: samples,
            sampleRate: AudioCaptureLogic.targetSampleRate
        )
        var transcript = Transcript(text: "")

        // Тот же повтор, что на файловом пути: модель срывается недетерминированно, и пустой
        // ответ на речь — сбой, а не итог (`TranscriptRecoveryLogic`).
        for attempt in 1...TranscriptRecoveryLogic.maximumAttempts {
            transcript = try await wrapped.transcribe(samples, language: language)
            guard TranscriptRecoveryLogic.shouldRetry(
                transcript: transcript,
                loudness: loudness,
                attempt: attempt
            ) else { break }
        }

        return HallucinatedSegmentLogic.cleaned(
            TranscriptRecoveryLogic.cleaned(transcript),
            loudness: loudness
        )
    }

    func unload() async {
        await wrapped.unload()
    }
}
