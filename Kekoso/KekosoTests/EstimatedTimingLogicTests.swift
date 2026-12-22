//
//  EstimatedTimingLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты оценочных таймкодов — тех, что достаются словам от модели, которая времён не отдаёт.
///
/// Оценка грубая по природе, и проверяется здесь не точность (её взять неоткуда), а свойства,
/// без которых сломались бы следующие слои: времена идут по возрастанию, не выходят за границы
/// окна, а слова несут ведущий пробел — в том же виде, в каком токены приходят от остальных
/// движков.
@Suite("Оценочные таймкоды (EstimatedTimingLogic)")
struct EstimatedTimingLogicTests {
    @Test("Слова раскладываются по окну равномерно и по порядку")
    func wordsAreSpreadEvenly() {
        let segments = EstimatedTimingLogic.segments(text: "раз два три четыре", from: 10, to: 14)

        #expect(segments.count == 4)
        #expect(segments.map(\.text) == ["раз", " два", " три", " четыре"])
        #expect(segments.first?.startTime == 10)
        #expect(segments.last?.endTime == 14)

        for (earlier, later) in zip(segments, segments.dropFirst()) {
            #expect(earlier.endTime <= later.startTime)
        }
    }

    @Test("Перекрытие с предыдущим окном отбрасывается с начала")
    func overlapIsSkipped() {
        let segments = EstimatedTimingLogic.segments(
            text: "раз два три четыре",
            from: 0,
            to: 4,
            skippingLeadingShare: 0.5
        )

        #expect(segments.map(\.text) == [" три", " четыре"])
        // Оставшиеся слова сохраняют своё место во времени, а не растягиваются на всё окно:
        // иначе вся запись поехала бы назад на величину перекрытия.
        #expect(segments.first?.startTime == 2)
    }

    @Test("Пустой текст и вырожденное окно дают пустой результат, а не сегменты с нулями")
    func degenerateInputsGiveNothing() {
        #expect(EstimatedTimingLogic.segments(text: "", from: 0, to: 5).isEmpty)
        #expect(EstimatedTimingLogic.segments(text: "   ", from: 0, to: 5).isEmpty)
        #expect(EstimatedTimingLogic.segments(text: "слово", from: 5, to: 5).isEmpty)
    }

    @Test("Отброшенное целиком окно не даёт сегментов")
    func fullyOverlappingWindowIsEmpty() {
        #expect(EstimatedTimingLogic.segments(
            text: "раз два",
            from: 0,
            to: 2,
            skippingLeadingShare: 1
        ).isEmpty)
    }
}
