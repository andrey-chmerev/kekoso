//
//  HallucinatedSegmentLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты отсева реплик, за которыми нет звука.
///
/// Проверяются обе стороны сделки. Что отсев **срабатывает** — на двух настоящих галлюцинациях,
/// пойманных полем 2026-08-29 («Субтитры сделал DimaTorzok» на 27-й секунде файла длиной 14,5
/// секунды и «Продолжение следует…» на 37-й секунде файла длиной 29). И что он **не срабатывает**
/// на тихой речи: цена лишней строки несопоставима с ценой потерянной реплики человека.
@Suite("Отсев выдуманных реплик (HallucinatedSegmentLogic)")
struct HallucinatedSegmentLogicTests {
    /// Карта записи заданной длительности: всюду речь обычной громкости.
    private func loudMap(seconds: Double) -> AudioLoudnessMap {
        AudioLoudnessMap(
            peaks: Array(repeating: 0.3, count: Int(seconds / AudioLoudnessMap.defaultWindowLength)),
            windowLength: AudioLoudnessMap.defaultWindowLength
        )
    }

    @Test("Реплика за концом записи вычёркивается — там нет не только звука, там нет файла")
    func segmentBeyondAudioIsDropped() {
        let segments = [
            Segment(text: "Это была проверка функционала.", startTime: 12.9, endTime: 14.1),
            Segment(text: "Субтитры сделал DimaTorzok", startTime: 27.7, endTime: 29.1)
        ]

        let kept = HallucinatedSegmentLogic.filter(segments, loudness: loudMap(seconds: 14.54))

        #expect(kept.count == 1)
        #expect(kept.first?.text == "Это была проверка функционала.")
    }

    @Test("Реплика на тишине внутри записи вычёркивается тоже")
    func segmentOnSilenceIsDropped() {
        let window = AudioLoudnessMap.defaultWindowLength
        // Первая секунда звучит, вторая — цифровой ноль.
        let peaks = Array(repeating: Float(0.3), count: Int(1 / window))
            + Array(repeating: Float(0), count: Int(1 / window))
        let map = AudioLoudnessMap(peaks: peaks, windowLength: window)

        let segments = [
            Segment(text: "Слышно", startTime: 0.1, endTime: 0.9),
            Segment(text: "Продолжение следует...", startTime: 1.2, endTime: 1.9)
        ]

        let kept = HallucinatedSegmentLogic.filter(segments, loudness: map)

        #expect(kept.map(\.text) == ["Слышно"])
    }

    @Test("Тихая речь остаётся: порог рассчитан на цифровой ноль, а не на шёпот")
    func quietSpeechSurvives() {
        let window = AudioLoudnessMap.defaultWindowLength
        // −40 дБ: тихая речь и шум комнаты в записи с микрофона.
        let map = AudioLoudnessMap(
            peaks: Array(repeating: 0.01, count: Int(2 / window)),
            windowLength: window
        )
        let segments = [Segment(text: "Еле слышно", startTime: 0.5, endTime: 1.5)]

        #expect(HallucinatedSegmentLogic.filter(segments, loudness: map).count == 1)
    }

    @Test("Без карты громкости расшифровка не трогается вовсе")
    func emptyMapKeepsEverything() {
        let segments = [Segment(text: "что угодно", startTime: 0, endTime: 1)]
        let empty = AudioLoudnessMap(peaks: [], windowLength: AudioLoudnessMap.defaultWindowLength)

        #expect(HallucinatedSegmentLogic.filter(segments, loudness: empty).count == 1)
    }

    @Test("Текст расшифровки пересобирается без вычеркнутых реплик")
    func cleanedTranscriptRebuildsText() {
        let transcript = Transcript(
            text: "Проверка функционала. Субтитры сделал DimaTorzok",
            segments: [
                Segment(text: "Проверка функционала.", startTime: 1, endTime: 2),
                Segment(text: " Субтитры сделал DimaTorzok", startTime: 27.7, endTime: 29.1)
            ]
        )

        let cleaned = HallucinatedSegmentLogic.cleaned(transcript, loudness: loudMap(seconds: 14.54))

        #expect(cleaned.text == "Проверка функционала.")
        #expect(cleaned.segments.count == 1)
    }

    @Test("Расшифровка без сегментов не трогается: сказать про неё нечего")
    func transcriptWithoutSegmentsIsUntouched() {
        let transcript = Transcript(text: "Текст без таймкодов")

        let cleaned = HallucinatedSegmentLogic.cleaned(transcript, loudness: loudMap(seconds: 10))

        #expect(cleaned == transcript)
    }

    @Test("Карта строится по пикам окон, а последнее неполное окно тоже считается")
    func mapCountsEveryWindow() {
        // Три окна по 0,05 с при 16 кГц — 800 сэмплов на окно; последнее заполнено наполовину.
        var samples = [Float](repeating: 0, count: 2000)
        samples[100] = 0.5
        samples[1900] = 0.25

        let map = AudioLoudnessMap.make(samples: samples, sampleRate: 16_000)

        #expect(map.peaks.count == 3)
        #expect(map.peaks[0] == 0.5)
        #expect(map.peaks[1] == 0)
        #expect(map.peaks[2] == 0.25)
    }

    @Test("Пик отрезка ищется по всем окнам, которые он задевает")
    func peakSpansEveryTouchedWindow() {
        let map = AudioLoudnessMap(peaks: [0, 0.4, 0], windowLength: 0.05)

        #expect(map.peak(from: 0, to: 0.15) == 0.4)
        #expect(map.peak(from: 0.1, to: 0.15) == 0)
        #expect(map.peak(from: 0.2, to: 0.3) == 0)
    }
}
