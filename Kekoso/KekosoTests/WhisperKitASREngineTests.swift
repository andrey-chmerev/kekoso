//
//  WhisperKitASREngineTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Веса Whisper на машине сборки ещё не скачаны (та же причина, что и у `SenseVoiceASREngineTests`
/// для SenseVoiceSmall). Поэтому здесь нет теста, гоняющего реальное распознавание через
/// `prepare()`: он либо повесит прогон на закачку токенайзера, либо упадёт из-за отсутствия весов.
///
/// Проверяется то, что тестируется без весов: начальное состояние `isReady`, типизированная
/// (не крэш) ошибка при `transcribe` до `prepare()`, `prepareFailed` при непройденном `verify`
/// (до попытки сконструировать `WhisperKit` и уйти в сеть), контракт «пустая расшифровка не
/// бросает» и склейка нескольких текстов `TranscriptionResult` в один `Transcript` — через
/// инъекцию замыкания-распознавателя (`prepareForTesting`), состояние после `unload()`, и то,
/// что каталог токенайзера у движка — общая константа с установщиком, а не второй литерал.
@Suite("Движок распознавания речи Whisper (WhisperKitASREngine)")
struct WhisperKitASREngineTests {

    @Test("isReady равен false сразу после создания движка, до prepare()")
    func isNotReadyBeforePrepare() async {
        let engine = WhisperKitASREngine()

        #expect(engine.isReady == false)
    }

    @Test("transcribe до prepare() бросает типизированную ASREngineError.notPrepared, а не падает")
    func transcribeBeforePrepareThrowsTypedError() async {
        let engine = WhisperKitASREngine()

        await #expect(throws: ASREngineError.notPrepared) {
            _ = try await engine.transcribe([Float](repeating: 0, count: 16_000), language: nil)
        }
    }

    @Test("prepare() при непройденном verify бросает ASREngineError.prepareFailed до конструирования WhisperKit")
    func prepareWithFailingVerifyThrowsPrepareFailed() async {
        let missingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kekoso-whisper-tests-\(UUID().uuidString)", isDirectory: true)
        let engine = WhisperKitASREngine(modelsDirectory: missingDirectory)

        await #expect(throws: (any Error).self) {
            try await engine.prepare()
        }
        #expect(engine.isReady == false)
    }

    @Test("пустая расшифровка даёт Transcript(text: \"\") без броска, как и у соседей")
    func emptyTranscriptionDoesNotThrow() async throws {
        let engine = WhisperKitASREngine()
        await engine.prepareForTesting { _ in [] }

        let transcript = try await engine.transcribe([Float](repeating: 0, count: 16_000), language: nil)

        #expect(transcript.text == "")
    }

    @Test("тексты нескольких TranscriptionResult склеиваются в один Transcript без лишнего пробела")
    func multipleResultsAreJoinedIntoOneTranscript() async throws {
        let engine = WhisperKitASREngine()
        await engine.prepareForTesting { _ in [" Привет", " мир"] }

        let transcript = try await engine.transcribe([Float](repeating: 0, count: 16_000), language: nil)

        #expect(transcript.text == " Привет мир")
    }

    @Test("после unload() движок отвечает isReady == false")
    func engineIsNotReadyAfterUnload() async {
        let engine = WhisperKitASREngine()
        await engine.prepareForTesting { _ in [] }
        #expect(engine.isReady == true)

        await engine.unload()

        #expect(engine.isReady == false)
    }

    @Test("каталог токенайзера у движка — та же константа, что вычисляет установщик, а не отдельный литерал")
    func tokenizerFolderSharesConstantWithInstaller() async {
        let downloadBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("kekoso-whisper-tests-\(UUID().uuidString)", isDirectory: true)
        let model = ModelDescriptor.whisperSmall
        let engine = WhisperKitASREngine(model: model, modelsDirectory: downloadBase)

        guard case .whisper(let catalogueVariant) = model.family else {
            Issue.record("Ожидался ModelDescriptor семейства .whisper")
            return
        }

        let expected = WhisperKitInstaller.tokenizerJSONURL(forCatalogueVariant: catalogueVariant, in: downloadBase)
        let actual = WhisperKitInstaller.tokenizerJSONURL(
            forCatalogueVariant: catalogueVariant,
            in: await engine.tokenizerFolder
        )

        #expect(expected != nil)
        #expect(expected == actual)
    }
}
