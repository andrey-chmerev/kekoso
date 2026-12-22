//
//  FluidAudioDecoderStateTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Сторож одного правила: состояние TDT-декодера всегда строится под ту модель, которая
/// сейчас загружена, а не под дефолт библиотеки.
///
/// Правило появилось не из красоты. `TdtDecoderState.make()` без аргумента даёт два слоя
/// LSTM — это верно для Parakeet v2/v3 и неверно для TDT-CTC 110M, где слой один. Из-за
/// дефолта модель качалась (217 МБ), показывала в библиотеке измеренные качество и скорость,
/// а `prepare()` падал **всегда**: CoreML отвергал состояние формы (2 × 1 × 640) при
/// ожидаемой (1 × 1 × 640). Тестами это не ловилось, потому что все они останавливаются на
/// конструировании движка — до реальных весов дело не доходит.
///
/// Проверка идёт по исходникам, а не по поведению: единственный честный способ поймать
/// регресс без CoreML-моделей на диске (тот же приём, что и в `KekosoThemeTests` — путь
/// считается от `#filePath`). Тест провалится ровно в тот момент, когда кто-то снова напишет
/// `TdtDecoderState.make()` без числа слоёв.
@Suite("Состояние TDT-декодера строится под загруженную модель")
struct FluidAudioDecoderStateTests {
    /// Файлы, где вообще упоминается `TdtDecoderState` — оба пути распознавания FluidAudio:
    /// диктовка (`FluidAudioASREngine`) и очередь файлов (`FluidAudioFileTranscriber`).
    private static let sources = [
        "Kekoso/ASR/FluidAudioASREngine.swift",
        "Kekoso/ASR/FluidAudioFileTranscriber.swift"
    ]

    private func source(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test("ни один вызов TdtDecoderState.make не полагается на дефолтные два слоя")
    func decoderStateNeverUsesDefaultLayerCount() throws {
        for path in Self.sources {
            let text = try source(path)

            #expect(
                !text.contains("TdtDecoderState.make()"),
                "\(path): TdtDecoderState.make() без decoderLayers — Parakeet TDT-CTC 110M снова перестанет подниматься"
            )
        }
    }

    @Test("оба пути распознавания спрашивают число слоёв у менеджера")
    func decoderStateAsksTheManagerForLayerCount() throws {
        for path in Self.sources {
            let text = try source(path)

            #expect(
                text.contains("TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)"),
                "\(path): число слоёв должно приходить из AsrManager.decoderLayerCount — оно описывает загруженные веса"
            )
        }
    }
}
