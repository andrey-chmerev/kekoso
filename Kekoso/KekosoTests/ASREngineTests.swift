//
//  ASREngineTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Веса модели Parakeet TDT v3 (≈483 МБ) на машине сборки ещё не скачаны —
/// их загрузку делает параллельная задача (`ModelStore`). Поэтому здесь
/// намеренно НЕТ теста, вызывающего `prepare()`: он либо повесит прогон на
/// минуты, либо упадёт из-за отсутствия весов.
///
/// Проверяется то, что тестируется без весов: начальное состояние `isReady`,
/// типизированная (не крэш) ошибка при `transcribe` до `prepare()`,
/// конструирование `Transcript`/`Segment` и их дефолты, явная установка
/// офлайн-флага FluidAudio в конструкторе.
///
/// Отложено на ручную проверку после появления модели: сквозное распознавание,
/// задержка на репликах 2–5 секунд, peak RAM модели.
@Suite("Движок распознавания речи (ASREngine)")
struct ASREngineTests {

    // `FluidAudioASREngine.init` вызывает `ModelDownloadScope.enableOfflineMode()` —
    // процессный флаг FluidAudio, общий с `ModelDownloadScopeTests`, `MCPLibraryToolsTests` и
    // `ModelStoreTests`. Каждый тест ниже, конструирующий движок, обёрнут в
    // `GlobalOfflineModeGate.shared.withExclusiveAccess`, иначе конструктор мог бы застать
    // сеть открытой другим сьютом и молча заново включить офлайн раньше времени
    // (см. doc-комментарий `ModelDownloadScopeTestSupport.swift`).

    @Test("isReady равен false сразу после создания движка, до prepare()")
    func isNotReadyBeforePrepare() async {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            let engine = FluidAudioASREngine()

            #expect(engine.isReady == false)
        }
    }

    @Test("transcribe до prepare() бросает типизированную ASREngineError.notPrepared, а не падает")
    func transcribeBeforePrepareThrowsTypedError() async {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            let engine = FluidAudioASREngine()

            await #expect(throws: ASREngineError.notPrepared) {
                _ = try await engine.transcribe([Float](repeating: 0, count: 16_000), language: nil)
            }
        }
    }

    @Test("конструктор FluidAudioASREngine явно включает офлайн-режим FluidAudio (ModelHub.offlineMode)")
    func initSetsOfflineModeFlag() async {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            _ = FluidAudioASREngine()

            #expect(FluidAudioASREngine.isOfflineModeEnabled == true)
        }
    }

    @Test("Transcript по умолчанию не содержит сегментов")
    func transcriptDefaultsToEmptySegments() {
        let transcript = Transcript(text: "привет")

        #expect(transcript.text == "привет")
        #expect(transcript.segments.isEmpty)
    }

    @Test("Transcript хранит переданные сегменты как есть")
    func transcriptKeepsProvidedSegments() {
        let segment = Segment(text: "слово", startTime: 0.1, endTime: 0.4)
        let transcript = Transcript(text: "слово", segments: [segment])

        #expect(transcript.segments == [segment])
    }

    @Test("Segment по умолчанию имеет нулевые таймкоды")
    func segmentDefaultsToZeroTimings() {
        let segment = Segment(text: "слово")

        #expect(segment.startTime == 0)
        #expect(segment.endTime == 0)
    }

    @Test("ASREngineError.notPrepared имеет непустое текстовое описание")
    func notPreparedHasLocalizedDescription() {
        let error = ASREngineError.notPrepared

        #expect(error.errorDescription?.isEmpty == false)
    }
}
