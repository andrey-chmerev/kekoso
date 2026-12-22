//
//  ParakeetInstaller.swift
//  Kekoso
//

import FluidAudio
import Foundation

/// Установщик семейства Parakeet (`AsrModels.download`) — обе модели каталога, v3 и
/// TDT-CTC 110M, обслуживаются одной реализацией: версия берётся из `ModelDescriptor.family`,
/// а не зашивается в тип.
///
/// Тело загрузки перенесено из `FluidAudioModelStore` без изменения поведения. Сохранено всё,
/// ради чего гибридная реализация вообще существует:
/// - различение обрыва связи и блокировки хоста (`DownloadErrorClassifier`) — корпоративный
///   прокси должен давать внятное объяснение, а не бесконечный прогресс;
/// - повторное выставление исключения из Time Machine после записи файлов (файловые операции
///   сбрасывают флаг, см. `ModelStorage.reapplyBackupExclusion`);
/// - `verify` сразу после загрузки, а не на первом `prepare()` движка.
///
/// **Ловушка параметра `to:` (Pitfall 2).** У `AsrModels.download` это не «каталог, куда
/// положить»: внутри вызывается `deletingLastPathComponent()`, и файлы уходят в
/// `<родитель переданного пути>/<folderName репозитория>`. Передача `Models.noindex` напрямую
/// положила бы модель на уровень выше, потеряв суффикс `.noindex`, на котором держится
/// исключение из Spotlight (R19). Поэтому в `to:` передаётся ПОЛНЫЙ путь
/// `<Models.noindex>/<directoryName>`, а `directoryName` каждой модели каталога равен
/// `Repo.<case>.folderName` — после `deletingLastPathComponent()` путь возвращается к себе же.
/// У `ModelHub.download` (семейство SenseVoice) параметр `to:` ведёт себя **наоборот** —
/// см. `FluidRepoInstaller`.
nonisolated struct ParakeetInstaller: ModelInstalling {
    private let storage: ModelStorage
    /// `nonisolated(unsafe)` — по той же причине, что и у `ModelStorage.fileManager`:
    /// `FileManager` не `Sendable`, но `.default` потокобезопасен, а делегат не выставляется.
    private nonisolated(unsafe) let fileManager: FileManager

    /// Точность энкодера. Обе модели каталога — int8; параметр оставлен настройкой установщика,
    /// а не полем дескриптора, потому что для версий с совмещённым энкодером
    /// (`hasFusedEncoder`, это 110M) он вообще не участвует в резолве файлов.
    private let encoderPrecision: ParakeetEncoderPrecision

    init(
        storage: ModelStorage,
        fileManager: FileManager = .default,
        encoderPrecision: ParakeetEncoderPrecision = .int8
    ) {
        self.storage = storage
        self.fileManager = fileManager
        self.encoderPrecision = encoderPrecision
    }

    // MARK: - install

    func install(_ model: ModelDescriptor, progress: @escaping (DownloadProgress) -> Void) async throws {
        let version = try parakeetVersion(of: model)

        // Каталог создаём ДО проверки места: `ensureFreeSpace` смотрит объём тома по
        // существующему каталогу, а на "чистой" машине не существует ещё и родительская
        // директория — проверка тома упала бы файловой ошибкой вместо содержательного
        // `.insufficientDiskSpace`.
        try storage.createDirectoryIfNeeded()
        try storage.ensureFreeSpace(model.approximateTotalSizeBytes)

        let directory = modelDirectory(for: model)
        do {
            // Сеть открыта только на время явной установки (R7): вне этого блока
            // `ModelHub.offlineMode` возвращается в `true`, и движок не может уйти в сеть сам.
            _ = try await ModelDownloadScope.allowingNetwork {
                // Тип `fluidProgress` выводится компилятором из `FluidAudio.ProgressHandler` —
                // писать его явно нельзя: пакет экспортирует ОДНОИМЁННУЮ с модулем структуру
                // `FluidAudio`, из-за чего квалификатор `FluidAudio.DownloadProgress`
                // резолвится в «член структуры», а не «тип из модуля». Свои одноимённые типы
                // квалифицируем через имя модуля `Kekoso`.
                try await AsrModels.download(
                    to: directory,
                    version: version,
                    encoderPrecision: encoderPrecision,
                    progressHandler: { fluidProgress in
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

        // Структурная проверка сразу после загрузки: если `AsrModels.download` молча не
        // дотянула файл, лучше узнать об этом здесь, чем на первом `prepare()` движка.
        try verify(model)
    }

    // MARK: - verify

    /// Структурная проверка в два вопроса. `AsrModels.modelsExist(at:version:encoderPrecision:)`
    /// отвечает на первый — все ли обязательные файлы на месте, тем же списком, которым
    /// сверяется сама `AsrModels.load`. `ModelLayoutCheck.isIntact` — на второй: дописано ли
    /// то, что лежит. Второй вопрос приходится задавать самим: в FluidAudio 0.15.6
    /// `AsrModels.modelsExist` осталась голой проверкой существования путей, тогда как соседняя
    /// `SenseVoiceModels.modelsExist` требует `coremldata.bin` и отвергает `*.partial`.
    ///
    /// Без второго вопроса оборванная загрузка Parakeet — модели, на которой держатся и
    /// диктовка по умолчанию, и вся очередь файлов, — числилась бы установленной (см.
    /// doc-комментарий `ModelLayoutCheck`).
    ///
    /// Побайтовой сверки (SHA-256) здесь по-прежнему нет: её делал самодельный загрузчик,
    /// которого в гибриде больше нет, — за целостность байт отвечает докачка по `Range`
    /// на стороне FluidAudio.
    func verify(_ model: ModelDescriptor) throws {
        let version = try parakeetVersion(of: model)
        let directory = modelDirectory(for: model)
        guard AsrModels.modelsExist(
            at: directory, version: version, encoderPrecision: encoderPrecision
        ), ModelLayoutCheck.isIntact(at: directory, fileManager: fileManager) else {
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

    /// Версия Parakeet из семейства модели. Чужое семейство — ошибка маршрутизации диспетчера,
    /// и молчать о ней нельзя: попытка скачать Whisper загрузчиком Parakeet положила бы файлы
    /// не туда и оставила бы модель «установленной, но нерабочей».
    private func parakeetVersion(of model: ModelDescriptor) throws -> AsrModelVersion {
        guard case .parakeet(let version) = model.family else {
            throw ModelInstallingError.unsupportedFamily(modelIdentifier: model.identifier)
        }
        return version
    }
}
