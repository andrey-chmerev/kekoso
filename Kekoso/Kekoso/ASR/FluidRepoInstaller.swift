//
//  FluidRepoInstaller.swift
//  Kekoso
//

import FluidAudio
import Foundation

/// Установщик семейства репозиториев FluidInference (`ModelHub.download`) — на сегодня в
/// каталоге это только SenseVoiceSmall, но реализация не завязана на конкретную модель:
/// маршрутизация идёт по `ModelDescriptor.family == .senseVoice`, как у `ParakeetInstaller`
/// для своего семейства.
///
/// **Ловушка параметра `to:` у `ModelHub.download` (см. doc-комментарий `ParakeetInstaller`,
/// Pitfall 2) — здесь она устроена НАОБОРОТ.** У `AsrModels.download` (Parakeet) `to:` — это
/// полный путь модели, и вызов сам поднимается на уровень выше. У `ModelHub.download`
/// (это семейство) `to:` — РОДИТЕЛЬСКИЙ каталог: внутри вызова путь строится как
/// `directory.appendingPathComponent(repo.folderName)`. Поэтому сюда передаётся
/// `storage.modelsDirectoryURL` (сам `Models.noindex`) без дописывания имени модели —
/// дописывание было бы верным для Parakeet и ошибочным здесь.
nonisolated struct FluidRepoInstaller: ModelInstalling {
    private let storage: ModelStorage
    /// `nonisolated(unsafe)` — по той же причине, что и у `ModelStorage.fileManager`:
    /// `FileManager` не `Sendable`, но `.default` потокобезопасен, а делегат не выставляется.
    private nonisolated(unsafe) let fileManager: FileManager

    /// Точность энкодера SenseVoice. Единственная модель каталога — int8; параметр оставлен
    /// настройкой установщика по тому же соображению, что и у `ParakeetInstaller`.
    private let encoderPrecision: SenseVoiceEncoderPrecision

    init(
        storage: ModelStorage,
        fileManager: FileManager = .default,
        encoderPrecision: SenseVoiceEncoderPrecision = .int8
    ) {
        self.storage = storage
        self.fileManager = fileManager
        self.encoderPrecision = encoderPrecision
    }

    // MARK: - install

    func install(_ model: ModelDescriptor, progress: @escaping (DownloadProgress) -> Void) async throws {
        try requireSenseVoiceFamily(of: model)

        // Каталог создаём ДО проверки места — см. doc-комментарий `ParakeetInstaller.install`
        // для того же порядка вызовов.
        try storage.createDirectoryIfNeeded()
        try storage.ensureFreeSpace(model.approximateTotalSizeBytes)

        do {
            // Сеть открыта только на время явной установки (R7) — см. `ModelDownloadScope`.
            try await ModelDownloadScope.allowingNetwork {
                // `directory:` — РОДИТЕЛЬСКИЙ каталог для этого вызова (см. doc-комментарий типа
                // выше): дописывание `repo.folderName` делает сам `ModelHub.download`.
                try await ModelHub.download(
                    .senseVoiceSmall,
                    to: storage.modelsDirectoryURL,
                    variant: encoderPrecision.rawValue,
                    progressHandler: { fluidProgress in
                        // Тип выводится компилятором из `FluidAudio.ProgressHandler` — писать
                        // его явно нельзя (см. doc-комментарий `ParakeetInstaller.install`,
                        // тот же конфликт имён с модулем `FluidAudio`).
                        let phase: Kekoso.DownloadPhase
                        switch fluidProgress.phase {
                        case .listing:
                            phase = .listing
                        case .downloading(let completedFiles, let totalFiles):
                            phase = .downloading(completed: completedFiles, total: totalFiles)
                        case .compiling:
                            phase = .compiling
                        }
                        progress(Kekoso.DownloadProgress(
                            phase: phase, fractionCompleted: fluidProgress.fractionCompleted))
                    }
                )
            }
        } catch {
            throw DownloadErrorClassifier.classify(error)
        }

        // Файловые операции загрузки сбрасывают флаг исключения из Time Machine — выставляем
        // заново (Pitfall 34).
        try storage.reapplyBackupExclusion()

        // Структурная проверка сразу после загрузки — см. тот же довод у `ParakeetInstaller`.
        try verify(model)
    }

    // MARK: - verify

    /// Структурная проверка через `SenseVoiceModels.modelsExist(at:precision:)` — тот же список
    /// обязательных файлов, которым сверяется сама `SenseVoiceModels.load`.
    func verify(_ model: ModelDescriptor) throws {
        try requireSenseVoiceFamily(of: model)
        let directory = modelDirectory(for: model)
        guard SenseVoiceModels.modelsExist(at: directory, precision: encoderPrecision) else {
            throw ModelStoreError.fileMissing(path: directory.path)
        }
    }

    // MARK: - remove

    func remove(_ model: ModelDescriptor) throws {
        let directory = modelDirectory(for: model)
        guard fileManager.fileExists(atPath: directory.path) else { return }
        try fileManager.removeItem(at: directory)
    }

    // MARK: - Пути и семейство

    private func modelDirectory(for model: ModelDescriptor) -> URL {
        storage.modelsDirectoryURL.appendingPathComponent(model.directoryName)
    }

    /// Чужое семейство — ошибка маршрутизации диспетчера, и молчать о ней нельзя: попытка
    /// скачать Parakeet вызовом `ModelHub.download` положила бы файлы не туда.
    private func requireSenseVoiceFamily(of model: ModelDescriptor) throws {
        guard case .senseVoice = model.family else {
            throw ModelInstallingError.unsupportedFamily(modelIdentifier: model.identifier)
        }
    }
}
