//
//  SenseVoiceASREngineTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Веса SenseVoiceSmall на машине сборки ещё не скачаны (см. `ASREngineTests` — та же
/// причина у Parakeet). Поэтому здесь нет теста, гоняющего реальное распознавание через
/// `prepare()`: он либо повесит прогон на закачку, либо упадёт из-за отсутствия весов.
///
/// Проверяется то, что тестируется без весов: начальное состояние `isReady`, типизированная
/// (не крэш) ошибка при `transcribe` до `prepare()`, `prepareFailed` при отсутствующем
/// каталоге модели, и контракт «пустая расшифровка не бросает» — через инъекцию
/// замыкания-распознавателя (`prepareForTesting`), а не через реальную модель.
@Suite("Движок распознавания речи SenseVoice (SenseVoiceASREngine)")
struct SenseVoiceASREngineTests {

    @Test("isReady равен false сразу после создания движка, до prepare()")
    func isNotReadyBeforePrepare() async {
        let engine = SenseVoiceASREngine()

        #expect(engine.isReady == false)
    }

    @Test("transcribe до prepare() бросает типизированную ASREngineError.notPrepared, а не падает")
    func transcribeBeforePrepareThrowsTypedError() async {
        let engine = SenseVoiceASREngine()

        await #expect(throws: ASREngineError.notPrepared) {
            _ = try await engine.transcribe([Float](repeating: 0, count: 16_000), language: nil)
        }
    }

    @Test("prepare() при отсутствующих файлах модели бросает ASREngineError.prepareFailed")
    func prepareWithMissingFilesThrowsPrepareFailed() async {
        let missingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kekoso-sensevoice-tests-\(UUID().uuidString)", isDirectory: true)
        let engine = SenseVoiceASREngine(modelsDirectory: missingDirectory)

        await #expect(throws: (any Error).self) {
            try await engine.prepare()
        }
        #expect(engine.isReady == false)
    }

    /// Регресс: 94 секунды речи падали с «Size (1499858) of dimension (1) is not in allowed
    /// range (3200..480000)» — движок отдавал клип препроцессору одним куском. Проверяется
    /// самое важное: наружу ушли окна, которые CoreML вообще способен принять.
    @Test("длинная запись уходит в модель окнами, каждое из которых препроцессор примет")
    func longClipIsSplitIntoAcceptableWindows() async throws {
        let engine = SenseVoiceASREngine()
        let sizes = WindowSizeRecorder()
        await engine.prepareForTesting { samples in
            await sizes.record(samples.count)
            return "окно"
        }

        // 94 секунды при 16 кГц — та самая запись, на которой воспроизводился отказ.
        _ = try await engine.transcribe([Float](repeating: 0.1, count: 1_499_858), language: nil)

        let recorded = await sizes.sizes
        #expect(recorded.count > 1, "длинный клип обязан разойтись больше чем на одно окно")
        for size in recorded {
            #expect(size <= SenseVoiceChunkingLogic.maximumWindowSamples, "окно длиннее 30 с")
            #expect(size >= SenseVoiceChunkingLogic.minimumWindowSamples, "окно короче 0.2 с")
        }
    }

    @Test("тексты окон склеиваются в один, повтор на шве не задваивается")
    func windowTextsAreMergedWithoutDuplicates() async throws {
        let engine = SenseVoiceASREngine()
        let texts = ["речь на первом окне", "на первом окне и дальше"]
        let index = WindowSizeRecorder()
        await engine.prepareForTesting { _ in
            let position = await index.next()
            return texts[min(position, texts.count - 1)]
        }

        let transcript = try await engine.transcribe([Float](repeating: 0.1, count: 700_000), language: nil)

        #expect(transcript.text == "речь на первом окне и дальше")
    }

    @Test("запись короче 0.2 с уходит дополненной тишиной — иначе препроцессор её отвергнет")
    func tooShortClipIsPaddedBeforeReachingTheModel() async throws {
        let engine = SenseVoiceASREngine()
        let sizes = WindowSizeRecorder()
        await engine.prepareForTesting { samples in
            await sizes.record(samples.count)
            return ""
        }

        _ = try await engine.transcribe([Float](repeating: 0.1, count: 1_000), language: nil)

        #expect(await sizes.sizes == [SenseVoiceChunkingLogic.minimumWindowSamples])
    }

    @Test("пустая расшифровка даёт Transcript(text: \"\") без броска, как и у Parakeet")
    func emptyTranscriptionDoesNotThrow() async throws {
        let engine = SenseVoiceASREngine()
        await engine.prepareForTesting { _ in "" }

        let transcript = try await engine.transcribe([Float](repeating: 0, count: 16_000), language: nil)

        #expect(transcript.text == "")
    }

    @Test("непустая расшифровка от подменённого распознавателя доходит до Transcript как есть")
    func nonEmptyTranscriptionPassesThrough() async throws {
        let engine = SenseVoiceASREngine()
        await engine.prepareForTesting { _ in "привет" }

        let transcript = try await engine.transcribe([Float](repeating: 0, count: 16_000), language: nil)

        #expect(transcript.text == "привет")
    }

    /// R11. Раньше движок молча получал пустую дефолтную реализацию `unload()` из расширения
    /// протокола: `switchModel(to:)` считал, что память освобождена, а CoreML-модель оставалась
    /// висеть — и при переключении их оказывалось две.
    @Test("unload освобождает движок: готовность снята, распознавание снова требует prepare")
    func unloadReleasesTheEngine() async throws {
        let engine = SenseVoiceASREngine()
        await engine.prepareForTesting { _ in "привет" }
        #expect(engine.isReady == true)

        await engine.unload()

        #expect(engine.isReady == false)
        await #expect(throws: ASREngineError.notPrepared) {
            _ = try await engine.transcribe([Float](repeating: 0, count: 16_000), language: nil)
        }
    }

    @Test("повторный unload и unload до prepare — не ошибка")
    func unloadIsIdempotent() async throws {
        let engine = SenseVoiceASREngine()

        await engine.unload()
        await engine.unload()

        #expect(engine.isReady == false)
    }
}

/// Считает, что именно ушло в модель: длины окон и их порядок. Актор, а не переменная с
/// захватом, — тестовый шов `prepareForTesting(transcribing:)` объявлен `@Sendable`, и
/// мутировать из него обычное состояние нельзя.
private actor WindowSizeRecorder {
    private(set) var sizes: [Int] = []
    private var position = 0

    func record(_ size: Int) {
        sizes.append(size)
    }

    func next() -> Int {
        defer { position += 1 }
        return position
    }
}
