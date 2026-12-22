//
//  TranscriptRecoveryLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты спасения расшифровки, которую модель сорвала.
///
/// Поводом послужил замер полем 2026-08-29: четыре прогона одного и того же файла дали два
/// пустых результата, один верный текст и один — тот же текст, принятый за украинский. Здесь
/// проверяется, что пустой ответ на живой звук приводит к повтору, а пустой ответ на тишину —
/// нет: лишний прогон модели на часовой записи стоит человеку минут.
@Suite("Спасение сорванной расшифровки (TranscriptRecoveryLogic)")
struct TranscriptRecoveryLogicTests {
    /// Карта записи, в которой кто-то говорил.
    private var speech: AudioLoudnessMap {
        AudioLoudnessMap(
            peaks: Array(repeating: 0.3, count: 100),
            windowLength: AudioLoudnessMap.defaultWindowLength
        )
    }

    /// Карта тишины той же длины.
    private var silence: AudioLoudnessMap {
        AudioLoudnessMap(
            peaks: Array(repeating: 0, count: 100),
            windowLength: AudioLoudnessMap.defaultWindowLength
        )
    }

    /// То, что модель отдаёт на сорванном прогоне.
    private var blank: Transcript {
        Transcript(
            text: "<|startoftranscript|><|ru|><|transcribe|><|0.00|><|endoftext|>",
            segments: [Segment(
                text: "<|startoftranscript|><|ru|><|transcribe|><|0.00|><|endoftext|>",
                startTime: 0,
                endTime: 22.58
            )]
        )
    }

    @Test("Пустая расшифровка записи, в которой говорили, повторяется")
    func blankOnSpeechIsRetried() {
        #expect(TranscriptRecoveryLogic.shouldRetry(transcript: blank, loudness: speech, attempt: 1))
        #expect(TranscriptRecoveryLogic.shouldRetry(transcript: blank, loudness: speech, attempt: 2))
    }

    @Test("Попытки не бесконечны — после последней повтора нет")
    func attemptsAreBounded() {
        #expect(!TranscriptRecoveryLogic.shouldRetry(
            transcript: blank,
            loudness: speech,
            attempt: TranscriptRecoveryLogic.maximumAttempts
        ))
    }

    @Test("Пустая расшифровка тишины — верный ответ, повторять нечего")
    func blankOnSilenceIsNotRetried() {
        #expect(!TranscriptRecoveryLogic.shouldRetry(transcript: blank, loudness: silence, attempt: 1))
    }

    @Test("Распознанный текст не повторяется, даже если звука много")
    func realTextIsNotRetried() {
        let transcript = Transcript(
            text: "директор ЦРУ прилетал",
            segments: [Segment(text: "директор ЦРУ прилетал", startTime: 1, endTime: 3)]
        )

        #expect(!TranscriptRecoveryLogic.shouldRetry(transcript: transcript, loudness: speech, attempt: 1))
    }

    @Test("Без карты громкости повтора нет: неизвестно, был ли там звук")
    func missingLoudnessMeansNoRetry() {
        #expect(!TranscriptRecoveryLogic.shouldRetry(transcript: blank, loudness: nil, attempt: 1))
    }

    @Test("Служебные токены модели до человека не доходят")
    func specialTokensAreStripped() {
        #expect(TranscriptRecoveryLogic.strippedOfSpecialTokens(
            "<|startoftranscript|><|ru|>привет<|endoftext|>"
        ) == "привет")
        #expect(TranscriptRecoveryLogic.strippedOfSpecialTokens("чистый текст") == "чистый текст")
    }

    @Test("Расшифровка из одних токенов считается пустой")
    func tokenOnlyTranscriptIsBlank() {
        #expect(TranscriptRecoveryLogic.isBlank(blank))
        #expect(!TranscriptRecoveryLogic.isBlank(Transcript(text: "слово")))
    }

    @Test("Чистка убирает токены и из текста, и из сегментов, а пустые сегменты выбрасывает")
    func cleaningRemovesTokenSegments() {
        let transcript = Transcript(
            text: "<|startoftranscript|>привет",
            segments: [
                Segment(text: "<|startoftranscript|>", startTime: 0, endTime: 0.1),
                Segment(text: "привет", startTime: 0.2, endTime: 0.8)
            ]
        )

        let cleaned = TranscriptRecoveryLogic.cleaned(transcript)

        #expect(cleaned.text == "привет")
        #expect(cleaned.segments.map(\.text) == ["привет"])
    }

    @Test("Задержка старта заметна человеку от двух секунд")
    func startDelayThreshold() {
        #expect(!CallRecordingLogic.shouldReportStartDelay(0.3))
        #expect(!CallRecordingLogic.shouldReportStartDelay(1.9))
        #expect(CallRecordingLogic.shouldReportStartDelay(2))
        #expect(CallRecordingLogic.shouldReportStartDelay(12.3))
    }

    @Test("Сообщение о задержке называет число секунд")
    func startDelayNoticeNamesSeconds() {
        #expect(CallRecordingNotices.startDelayed(bySeconds: 12.3).contains("12"))
    }
}
