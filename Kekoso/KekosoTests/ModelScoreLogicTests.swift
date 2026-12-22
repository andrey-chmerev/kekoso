//
//  ModelScoreLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing

@testable import Kekoso

@Suite("Шкалы 1–5 из измеренных чисел")
struct ModelScoreLogicTests {
    private static let source = URL(string: "https://example.com/benchmark")!

    @Test(
        "границы шкалы качества по WER% — строго меньше",
        arguments: [
            (1.99, 5), (2.0, 4),
            (2.99, 4), (3.0, 3),
            (3.99, 3), (4.0, 2),
            (5.99, 2), (6.0, 1)
        ]
    )
    func qualityScoreBoundaries(werPercent: Double, expected: Int) {
        #expect(ModelScoreLogic.qualityScore(werPercent: werPercent) == expected)
    }

    @Test(
        "границы шкалы скорости по RTFx — не меньше",
        arguments: [
            (99.99, 4), (100.0, 5),
            (39.99, 3), (40.0, 4),
            (14.99, 2), (15.0, 3),
            (4.99, 1), (5.0, 2)
        ]
    )
    func speedScoreBoundaries(rtfx: Double, expected: Int) {
        #expect(ModelScoreLogic.speedScore(rtfx: rtfx) == expected)
    }

    @Test("nil-метрика качества даёт score 0")
    func qualityScoreForNilMetric() {
        #expect(ModelScoreLogic.qualityScore(for: nil) == 0)
    }

    @Test("nil-метрика скорости даёт score 0")
    func speedScoreForNilMetric() {
        #expect(ModelScoreLogic.speedScore(for: nil) == 0)
    }

    @Test("непустая метрика качества переиспользует qualityScore(werPercent:)")
    func qualityScoreForMetric() {
        let metric = ModelMetric(value: 2.5, context: "LibriSpeech test-clean", source: Self.source)
        #expect(ModelScoreLogic.qualityScore(for: metric) == 4)
    }

    /// Шкала обязана различать модели каталога, а не ставить всем поровну: колонка, где у
    /// каждой записи пять точек, не помогает выбрать — она делает вид, что выбирать не из чего.
    @Test("шкала качества различает записи каталога, а не выдаёт всем одно и то же")
    func qualityScoreSeparatesTheCatalogue() {
        let scores = Set(ModelCatalogue.all.map { ModelScoreLogic.qualityScore(for: $0.quality) })

        #expect(scores.count > 1, "все модели каталога получили одинаковую оценку качества")
        #expect(!scores.contains(0), "у записи каталога нет измеренного качества")
    }

    @Test("непустая метрика скорости переиспользует speedScore(rtfx:)")
    func speedScoreForMetric() {
        let metric = ModelMetric(value: 122.3, context: "M4 Max")
        #expect(ModelScoreLogic.speedScore(for: metric) == 5)
    }

    @Test("шкала скорости тоже различает записи каталога")
    func speedScoreSeparatesTheCatalogue() {
        let scores = Set(ModelCatalogue.all.map { ModelScoreLogic.speedScore(for: $0.speed) })

        #expect(scores.count > 1, "все модели каталога получили одинаковую оценку скорости")
        #expect(!scores.contains(0), "у записи каталога нет измеренной скорости")
    }

    @Test("nil-метрика качества даёт notMeasuredText — ни одной точки, ни одного числа")
    func qualityTextForNilMetric() {
        #expect(ModelScoreLogic.qualityText(nil) == ModelScoreLogic.notMeasuredText)
    }

    @Test("nil-метрика скорости даёт notMeasuredText — ни одной точки, ни одного числа")
    func speedTextForNilMetric() {
        #expect(ModelScoreLogic.speedText(nil) == ModelScoreLogic.notMeasuredText)
    }

    @Test("подпись качества называет число без лишних нулей и упоминает context")
    func qualityTextMentionsContext() {
        let metric = ModelMetric(value: 7.2, context: "FLEURS ru", source: Self.source)
        #expect(ModelScoreLogic.qualityText(metric) == "WER 7.2% · FLEURS ru")
    }

    @Test("подпись скорости называет число без лишних нулей и упоминает context")
    func speedTextMentionsContext() {
        let metric = ModelMetric(value: 210, context: "M4 Pro", source: Self.source)
        #expect(ModelScoreLogic.speedText(metric) == "≈210× faster than real time · M4 Pro")
    }
}
