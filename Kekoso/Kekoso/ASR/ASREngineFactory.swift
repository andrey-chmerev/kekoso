//
//  ASREngineFactory.swift
//  Kekoso
//

import Foundation

/// Сопоставляет запись каталога (`ModelDescriptor.family`) с конкретной реализацией
/// `ASREngine` (Task 14, R10) — единственное место, которое знает, что все Parakeet-модели
/// каталога обслуживает один и тот же `FluidAudioASREngine` (параметризованный версией),
/// а Whisper- и SenseVoice-модели — свои собственные движки.
nonisolated enum ASREngineFactory {
    /// - Parameters:
    ///   - model: запись каталога (`ModelCatalogue.all`), для которой нужен движок.
    ///   - storage: хранилище моделей — источник каталога на диске, куда установщик
    ///     фактически кладёт бандлы (`storage.modelsDirectoryURL/<model.directoryName>`), та же
    ///     точка правды, что используют `defaultModelsDirectory()` каждого из движков.
    static func make(for model: ModelDescriptor, storage: ModelStorage) -> ASREngine {
        let modelDirectory = storage.modelsDirectoryURL.appendingPathComponent(model.directoryName)

        switch model.family {
        case .parakeet(let version):
            return FluidAudioASREngine(modelsDirectory: modelDirectory, version: version)
        case .senseVoice:
            return SenseVoiceASREngine(modelsDirectory: modelDirectory)
        case .whisper:
            // WhisperKitASREngine принимает общий каталог ModelStorage целиком, не подкаталог
            // модели — сам вычисляет путь весов через WhisperKitInstaller.weightsDirectory(for:in:)
            // (см. doc-комментарий типа).
            return WhisperKitASREngine(model: model, modelsDirectory: storage.modelsDirectoryURL)
        }
    }
}
