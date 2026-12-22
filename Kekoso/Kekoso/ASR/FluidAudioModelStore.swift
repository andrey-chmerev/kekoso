//
//  FluidAudioModelStore.swift
//  Kekoso
//

import FluidAudio
import Foundation

// MARK: - Каталог известных моделей
//
// Тип `FluidAudioModelStore` (реализация `ModelStore` для одного семейства Parakeet) удалён
// здесь (Task 13, 21.08.2026): его тело — гибридная загрузка через `AsrModels.download`,
// классификация сетевых ошибок и структурная проверка — переехало без изменения поведения в
// `ParakeetInstaller`, а маршрутизацию по всем семействам каталога взял на себя
// `CompositeModelStore`. Файл сохранён только как дом константы ниже: `parakeetTDTv3Int8` —
// не продуктовый дескриптор каталога (в каталоге его сменил
// `ModelDescriptor.parakeetTDTv3Int8Catalogued` из `ModelCatalogue.swift`), а внутренний контракт
// установки, на который всё ещё ссылаются `FluidAudioASREngine.defaultModelsDirectory()` и
// `AppEnvironment.activateDictation()`. Обе задачи, которые их правят (Task 14, Task 16), снимут
// последнюю ссылку — тогда эту константу (и файл) можно будет убрать.

nonisolated extension ModelDescriptor {
    /// Parakeet TDT v3 (int8 CoreML) — основная модель распознавания в онбординге, ≈483 МБ.
    ///
    /// `directoryName`/`repoRemotePath`/`componentPaths` дублируют то, что теперь резолвит
    /// сама `AsrModels.download` через `version`/`encoderPrecision` (см. `Repo.parakeetV3`,
    /// `ModelNames.ASR`, `ParakeetEncoderPrecision`) — оставлены как контракт `ModelDescriptor`
    /// (см. doc-комментарий типа в `ModelStore.swift`) и как документация состава модели,
    /// а не как вход в собственный обходчик дерева репозитория (которого в гибриде больше нет).
    static let parakeetTDTv3Int8 = ModelDescriptor(
        identifier: "parakeet-tdt-0.6b-v3-int8",
        displayName: "Parakeet TDT 0.6B v3 (int8)",
        directoryName: Repo.parakeetV3.folderName,
        repoRemotePath: Repo.parakeetV3.remotePath,
        componentPaths: [
            ModelNames.ASR.preprocessorFile,
            ParakeetEncoderPrecision.int8.encoderFileName,
            ModelNames.ASR.decoderFile,
            ModelNames.ASR.jointV3File,
            ModelNames.ASR.vocabularyFile
        ],
        approximateTotalSizeBytes: 483 * 1024 * 1024
    )
}
