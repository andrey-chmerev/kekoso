//
//  TranscriptionTimingTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты форматирования замеров фаз (`TranscriptionTimingLogic`). Сами замеры проверить
/// автотестом нельзя — они про живую сеть и живой Neural Engine, — но строка, по которой потом
/// принимается решение «что чинить», обязана быть однозначной.
@Suite("Замер фаз транскрибации (TranscriptionTimingLogic)")
struct TranscriptionTimingTests {
    @Test("секунды считаются вместе с дробной частью, а не только целые")
    func secondsIncludeFraction() {
        #expect(TranscriptionTimingLogic.seconds(.seconds(2)) == 2)
        #expect(abs(TranscriptionTimingLogic.seconds(.milliseconds(1500)) - 1.5) < 0.0001)
        #expect(abs(TranscriptionTimingLogic.seconds(.milliseconds(250)) - 0.25) < 0.0001)
    }

    @Test("во сколько раз работа быстрее реального времени")
    func realtimeFactorIsMediaOverWork() {
        let factor = TranscriptionTimingLogic.realtimeFactor(work: .seconds(60), mediaDuration: 600)

        #expect(factor == 10)
    }

    @Test("без известной длительности звука и при нулевой работе множителя нет")
    func realtimeFactorIsNilWithoutUsableInput() {
        #expect(TranscriptionTimingLogic.realtimeFactor(work: .seconds(60), mediaDuration: nil) == nil)
        #expect(TranscriptionTimingLogic.realtimeFactor(work: .seconds(60), mediaDuration: 0) == nil)
        #expect(TranscriptionTimingLogic.realtimeFactor(work: .zero, mediaDuration: 600) == nil)
    }

    @Test("строка замера перечисляет фазы по порядку и заканчивается итогом")
    func summaryListsPhasesInOrder() {
        let summary = TranscriptionTimingLogic.summary(
            label: "youtube",
            phases: [.init("prepare", .seconds(63)), .init("transcribe", .seconds(42))],
            total: .seconds(105)
        )

        #expect(summary == "youtube: prepare 63.0 | transcribe 42.0 | total 105.0")
    }

    @Test("множитель считается по названной фазе, а не по всей задаче")
    func summaryMeasuresRealtimeByNamedPhase() {
        let summary = TranscriptionTimingLogic.summary(
            label: "youtube",
            phases: [.init("prepare", .seconds(60)), .init("transcribe", .seconds(60))],
            total: .seconds(120),
            mediaDuration: 600,
            realtimePhase: "transcribe"
        )

        // 600 с звука за 60 с распознавания — десятикратно быстрее реального времени. По всей
        // задаче (120 с) вышло бы 5×, и правку тогда искали бы не в той фазе.
        #expect(summary.hasSuffix("media 600.0 | 10.0× realtime"))
    }

    @Test("без длительности звука строка обходится без множителя")
    func summaryOmitsRealtimeWithoutMediaDuration() {
        let summary = TranscriptionTimingLogic.summary(
            label: "file",
            phases: [.init("prepare", .milliseconds(200))],
            total: .milliseconds(200)
        )

        #expect(!summary.contains("realtime"))
        #expect(summary == "file: prepare 0.2 | total 0.2")
    }
}
