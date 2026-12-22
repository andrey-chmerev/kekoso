//
//  ASREngineFactoryTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Проверяет, что `ASREngineFactory.make(for:storage:)` возвращает правильный тип движка
/// для каждой из пяти записей каталога (Task 14, R10) — без обращения к реальным весам
/// на диске: конструкторы движков не грузят модель, пока не вызван `prepare()`.
@Suite("Фабрика движков распознавания речи (ASREngineFactory)")
struct ASREngineFactoryTests {
    /// Каталог во временной директории — фабрике достаточно валидного `ModelStorage`,
    /// сами файлы моделей на диске не нужны (конструкторы движков их не читают).
    private func makeStorage() -> ModelStorage {
        let baseDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ASREngineFactoryTests-\(UUID().uuidString)", isDirectory: true)
        return ModelStorage(baseDirectory: baseDirectory)
    }

    @Test("Обе модели Parakeet каталога получают FluidAudioASREngine")
    func parakeetModelsGetFluidAudioEngine() {
        let storage = makeStorage()

        let v3Engine = ASREngineFactory.make(for: .parakeetTDTv3Int8Catalogued, storage: storage)
        let ctcEngine = ASREngineFactory.make(for: .parakeetTdtCtc110m, storage: storage)

        #expect(v3Engine is FluidAudioASREngine)
        #expect(ctcEngine is FluidAudioASREngine)
    }

    @Test("Обе модели Parakeet сконфигурированы разными версиями FluidAudioASREngine")
    func parakeetModelsGetDifferentVersions() async throws {
        let storage = makeStorage()

        let v3Engine = try #require(
            ASREngineFactory.make(for: .parakeetTDTv3Int8Catalogued, storage: storage) as? FluidAudioASREngine
        )
        let ctcEngine = try #require(
            ASREngineFactory.make(for: .parakeetTdtCtc110m, storage: storage) as? FluidAudioASREngine
        )

        let v3VersionIdentifier = await v3Engine.versionIdentifierForTesting
        let ctcVersionIdentifier = await ctcEngine.versionIdentifierForTesting

        #expect(v3VersionIdentifier == "v3")
        #expect(ctcVersionIdentifier == "tdtCtc110m")
        #expect(v3VersionIdentifier != ctcVersionIdentifier)
    }

    @Test("SenseVoice-модель каталога получает SenseVoiceASREngine")
    func senseVoiceModelGetsSenseVoiceEngine() {
        let storage = makeStorage()

        let engine = ASREngineFactory.make(for: .senseVoiceSmallInt8, storage: storage)

        #expect(engine is SenseVoiceASREngine)
    }

    @Test("Обе модели Whisper каталога получают WhisperKitASREngine")
    func whisperModelsGetWhisperKitEngine() {
        let storage = makeStorage()

        let largeEngine = ASREngineFactory.make(for: .whisperLargeV3Turbo, storage: storage)
        let smallEngine = ASREngineFactory.make(for: .whisperSmall, storage: storage)

        #expect(largeEngine is WhisperKitASREngine)
        #expect(smallEngine is WhisperKitASREngine)
    }

    /// Регресс: смена активной модели падала с `EXC_BAD_ACCESS`, потому что протокол
    /// `ASREngine` под `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` изолировался главным
    /// актором, а вместе с ним и инициализаторы движков — и `nonisolated`-фабрика строила
    /// движок в обход этой изоляции (компилятор ограничивался предупреждением).
    ///
    /// Тест держит инвариант с двух сторон: он **не скомпилируется**, если протокол снова
    /// станет изолированным (вызов из `Task.detached` потребует `await` и hop), и падает в
    /// рантайме, если конструирование вне главного актора перестанет быть безопасным.
    @Test("Движок строится вне главного актора — фабрика не требует MainActor")
    func factoryWorksOffTheMainActor() async throws {
        let storage = makeStorage()

        let isReady = await Task.detached {
            let engine = ASREngineFactory.make(for: .whisperLargeV3Turbo, storage: storage)
            return engine.isReady
        }.value

        #expect(isReady == false)
    }

    @Test("unload() у FluidAudioASREngine безопасен и до prepare(), isReady остаётся false")
    func fluidAudioUnloadBeforePrepareIsSafe() async throws {
        let storage = makeStorage()
        let engine = try #require(
            ASREngineFactory.make(for: .parakeetTDTv3Int8Catalogued, storage: storage) as? FluidAudioASREngine
        )

        await engine.unload()

        #expect(engine.isReady == false)
    }

    @Test("После unload() движок (через ASREngine) отвечает isReady == false, а transcribe бросает notPrepared")
    func unloadResetsWhisperKitReadinessThroughProtocol() async throws {
        let storage = makeStorage()
        let engine = ASREngineFactory.make(for: .whisperLargeV3Turbo, storage: storage)
        let whisperEngine = try #require(engine as? WhisperKitASREngine)

        // Тестовый шов минует prepare() и реальные веса — engine используется дальше
        // как protocol-existential `ASREngine`, чтобы проверить именно протокольную точку
        // выгрузки (R11), а не конкретный actor-метод.
        await whisperEngine.prepareForTesting { _ in ["test"] }
        #expect(engine.isReady == true)

        await engine.unload()

        #expect(engine.isReady == false)
        await #expect(throws: ASREngineError.notPrepared) {
            _ = try await engine.transcribe([Float](repeating: 0, count: 16_000), language: nil)
        }
    }
}
