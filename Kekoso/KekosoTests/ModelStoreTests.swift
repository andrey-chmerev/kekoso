//
//  ModelStoreTests.swift
//  KekosoTests
//

import FluidAudio
import Foundation
import Testing

@testable import Kekoso

/// Гибридная реализация (Task 15, 17.08.2026; Parakeet-тело переехало в `ParakeetInstaller` за
/// диспетчер `CompositeModelStore` в Task 13, 21.08.2026): байты качает публичный
/// `AsrModels.download` FluidAudio — тесты поэтому НЕ гоняют собственную логику
/// докачки/обхода дерева репозитория (её больше нет, это дом FluidAudio), а проверяют то, что
/// осталось у нас: классификацию сетевых ошибок, структурную проверку `verify(_:)`,
/// `installedModels()` и `remove(_:)`. Здесь `CompositeModelStore` собран из настоящих
/// установщиков (не шпионов) — сама маршрутизация по семействам проверяется отдельно, в
/// `CompositeModelStoreTests` ниже. Реальную сеть и реальные ~470 МБ модели эти тесты не
/// трогают: модель, уже установленная на машине сборки в
/// `~/Library/Application Support/app.kekoso.Kekoso/Models.noindex/…`, не используется и не
/// удаляется — вся работа идёт на временном каталоге во `NSTemporaryDirectory()`.
@Suite("Хранилище моделей распознавания (ModelStore)")
struct ModelStoreTests {
    // MARK: - Общие фикстуры

    private func makeTemporaryStorage() -> (storage: ModelStorage, root: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ModelStoreTests-\(UUID().uuidString)", isDirectory: true)
        let modelsDirectory = root.appendingPathComponent("Models.noindex", isDirectory: true)
        return (ModelStorage(baseDirectory: modelsDirectory), root)
    }

    /// Игрушечная модель на "чужом" (не Parakeet) репозитории — используется только там, где
    /// реальный список обязательных файлов неважен (например, `remove` на пустом каталоге).
    private func makeTinyModel() -> ModelDescriptor {
        ModelDescriptor(
            identifier: "tiny-test-model",
            displayName: "Tiny Test Model",
            directoryName: "tiny-test-model",
            repoRemotePath: "TestOwner/test-repo",
            componentPaths: ["file.bin"],
            approximateTotalSizeBytes: 3
        )
    }

    /// Список обязательных файлов Parakeet TDT v3 (int8) — те же имена, которыми сверяется
    /// `AsrModels.load`/`AsrModels.modelsExist` (см. `ModelNames.ASR`,
    /// `ParakeetEncoderPrecision.int8.encoderFileName`), а не собственное предположение.
    private var requiredParakeetFiles: [String] {
        [
            ModelNames.ASR.preprocessorFile,
            ParakeetEncoderPrecision.int8.encoderFileName,
            ModelNames.ASR.decoderFile,
            ModelNames.ASR.jointV3File,
            ModelNames.ASR.vocabularyFile
        ]
    }

    /// Кладёт на диск все обязательные файлы модели Parakeet v3, как будто установка уже
    /// прошла успешно — `.mlmodelc`-бандлы как директории, файл словаря как обычный файл.
    /// Содержимое не имеет значения: и `installedModels()`, и `verify(_:)` — структурные
    /// проверки присутствия, не побайтовая сверка (см. doc-комментарий `verify(_:)`).
    private func placeInstalledParakeetFiles(storage: ModelStorage, model: ModelDescriptor) throws {
        let directory = storage.modelsDirectoryURL.appendingPathComponent(model.directoryName)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for fileName in requiredParakeetFiles {
            let path = directory.appendingPathComponent(fileName)
            if fileName.hasSuffix(".mlmodelc") {
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
                try Data("stub".utf8).write(to: path.appendingPathComponent("coremldata.bin"))
            } else {
                try Data("{}".utf8).write(to: path)
            }
        }
    }

    private func caseLabel(_ error: ModelStoreError) -> String {
        switch error {
        case .insufficientDiskSpace: return "insufficientDiskSpace"
        case .interrupted: return "interrupted"
        case .networkBlocked: return "networkBlocked"
        case .unexpectedStatusCode: return "unexpectedStatusCode"
        case .sizeMismatch: return "sizeMismatch"
        case .checksumMismatch: return "checksumMismatch"
        case .fileMissing: return "fileMissing"
        case .manifestMissing: return "manifestMissing"
        case .cancelled: return "cancelled"
        }
    }

    // MARK: - DownloadErrorClassifier (обрыв vs блокировка)

    @Test("классификатор: обрыв соединения (networkConnectionLost/timedOut) → .interrupted")
    func classifierMapsConnectionDropToInterrupted() {
        #expect(caseLabel(DownloadErrorClassifier.classify(URLError(.networkConnectionLost))) == "interrupted")
        #expect(caseLabel(DownloadErrorClassifier.classify(URLError(.timedOut))) == "interrupted")
    }

    @Test("классификатор: недоступный хост/TLS (cannotFindHost/secureConnectionFailed) → .networkBlocked")
    func classifierMapsUnreachableHostToNetworkBlocked() {
        #expect(caseLabel(DownloadErrorClassifier.classify(URLError(.cannotFindHost))) == "networkBlocked")
        #expect(caseLabel(DownloadErrorClassifier.classify(URLError(.secureConnectionFailed))) == "networkBlocked")
        #expect(caseLabel(DownloadErrorClassifier.classify(URLError(.cannotConnectToHost))) == "networkBlocked")
    }

    @Test("классификатор: отмена операции → .cancelled, не .interrupted")
    func classifierMapsCancellationSeparately() {
        #expect(caseLabel(DownloadErrorClassifier.classify(URLError(.cancelled))) == "cancelled")
    }

    @Test("классификатор: непрофильная ошибка (не URLError) → .interrupted как безопасный дефолт")
    func classifierMapsGenericErrorToInterrupted() {
        struct SomeError: Error {}
        #expect(caseLabel(DownloadErrorClassifier.classify(SomeError())) == "interrupted")
    }

    // MARK: - download — диспетчер доносит ошибку установщика как есть

    /// Раньше этот тест сам включал `ModelHub.offlineMode`, рассчитывая, что `AsrModels.download`
    /// детерминированно бросит ошибку без сети. После переезда на `CompositeModelStore` это
    /// сломалось: установщик внутри оборачивает загрузку в `ModelDownloadScope.allowingNetwork`,
    /// который специально СНИМАЕТ `offlineMode` на время установки (R7) — тест реально уходил
    /// в сеть на несколько минут. Классификацию сетевых ошибок `AsrModels.download` уже проверяют
    /// `DownloadErrorClassifier`-тесты выше и `ParakeetInstallerTests`; здесь достаточно и
    /// правильно проверить только то, что добавляет сам диспетчер — что ошибка установщика
    /// долетает до вызывающего без изменений, — подставив стаб-установщик вместо реального
    /// `ParakeetInstaller` и не трогая `ModelHub.offlineMode` вовсе.
    @Test("download: ошибка установщика доходит до вызывающего как есть, а не подменяется диспетчером")
    func downloadPropagatesInstallerErrorUnchanged() async throws {
        let expectedError = ModelStoreError.networkBlocked(reason: "test")
        let parakeet = SpyModelInstalling()
        parakeet.installError = expectedError
        let store = CompositeModelStore(
            parakeetInstaller: parakeet,
            senseVoiceInstaller: SpyModelInstalling(),
            whisperInstaller: SpyModelInstalling())
        let model = ModelDescriptor.parakeetTDTv3Int8

        do {
            try await store.download(model, progress: { _ in })
            Issue.record("ожидали ошибку от установщика")
        } catch let error as ModelStoreError {
            #expect(caseLabel(error) == caseLabel(expectedError))
        } catch {
            Issue.record("неожиданный тип ошибки: \(error)")
        }
    }

    // MARK: - verify — структурная проверка

    @Test("verify: все обязательные файлы на месте → не бросает")
    func verifySucceedsWhenAllRequiredFilesPresent() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.parakeetTDTv3Int8
        try placeInstalledParakeetFiles(storage: storage, model: model)

        let store = CompositeModelStore(storage: storage, knownModels: [model])

        try store.verify(model)
    }

    @Test("verify: не хватает одного из обязательных .mlmodelc-бандлов → .fileMissing")
    func verifyThrowsFileMissingWhenBundleAbsent() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.parakeetTDTv3Int8
        try placeInstalledParakeetFiles(storage: storage, model: model)

        // "Портим" установку: убираем один обязательный бандл, как будто загрузка прервалась
        // на середине.
        let directory = storage.modelsDirectoryURL.appendingPathComponent(model.directoryName)
        try FileManager.default.removeItem(at: directory.appendingPathComponent(ModelNames.ASR.decoderFile))

        let store = CompositeModelStore(storage: storage, knownModels: [model])

        do {
            try store.verify(model)
            Issue.record("ожидали ошибку .fileMissing")
        } catch let error as ModelStoreError {
            #expect(caseLabel(error) == "fileMissing")
        } catch {
            Issue.record("неожиданный тип ошибки: \(error)")
        }
    }

    @Test("verify: модель никогда не устанавливалась (пустой каталог) → .fileMissing")
    func verifyThrowsFileMissingWithoutPriorInstall() {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.parakeetTDTv3Int8

        let store = CompositeModelStore(storage: storage, knownModels: [model])

        do {
            try store.verify(model)
            Issue.record("ожидали ошибку .fileMissing")
        } catch let error as ModelStoreError {
            #expect(caseLabel(error) == "fileMissing")
        } catch {
            Issue.record("неожиданный тип ошибки: \(error)")
        }
    }

    // MARK: - installedModels

    @Test("installedModels: модель появляется в списке только когда все обязательные файлы на месте")
    func installedModelsReflectsStructuralCompleteness() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.parakeetTDTv3Int8

        let store = CompositeModelStore(storage: storage, knownModels: [model])
        #expect(store.installedModels().isEmpty)

        try placeInstalledParakeetFiles(storage: storage, model: model)

        #expect(store.installedModels() == [model])
    }

    // MARK: - remove

    @Test("remove: удаляет каталог установленной модели целиком")
    func removeDeletesModelDirectory() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.parakeetTDTv3Int8
        try placeInstalledParakeetFiles(storage: storage, model: model)

        let store = CompositeModelStore(storage: storage, knownModels: [model])
        #expect(store.installedModels() == [model])

        try store.remove(model)

        #expect(store.installedModels().isEmpty)
        let modelDirectory = storage.modelsDirectoryURL.appendingPathComponent(model.directoryName)
        #expect(!FileManager.default.fileExists(atPath: modelDirectory.path))
    }

    @Test("remove: не бросает ошибку, если модель уже отсутствует")
    func removeIsNoOpWhenAlreadyAbsent() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeTinyModel()
        let store = CompositeModelStore(storage: storage, knownModels: [model])

        try store.remove(model)
    }
}

// MARK: - CompositeModelStore — маршрутизация по семействам (Task 13, R6)

/// Установщик-шпион: вместо реальной сети только запоминает, с какими моделями его позвали.
/// Не привязан к конкретному семейству — какое семейство он "обслуживает" в конкретном тесте,
/// решает то, в какой слот инициализатора `CompositeModelStore` его подставили.
nonisolated final class SpyModelInstalling: ModelInstalling, @unchecked Sendable {
    private(set) var installedModels: [ModelDescriptor] = []
    private(set) var verifiedModels: [ModelDescriptor] = []
    private(set) var removedModels: [ModelDescriptor] = []

    /// Ошибка, которую бросит `verify(_:)` — по умолчанию `nil` (модель "установлена").
    /// Нужна для проверки `installedModels()`: диспетчер отбирает записи каталога по тому,
    /// бросил ли `verify` СВОЕГО установщика, а не заглядывает на диск сам.
    var verifyError: Error?

    /// Ошибка, которую бросит `install(_:progress:)` — нужна, чтобы проверить, что диспетчер
    /// доносит ошибку установщика до вызывающего как есть, не переклассифицируя её сам
    /// (классификацию уже делает конкретный установщик, см. `ParakeetInstallerTests`/
    /// `DownloadErrorClassifier`).
    var installError: Error?

    func install(_ model: ModelDescriptor, progress: @escaping (Kekoso.DownloadProgress) -> Void) async throws {
        installedModels.append(model)
        if let installError { throw installError }
    }

    func verify(_ model: ModelDescriptor) throws {
        verifiedModels.append(model)
        if let verifyError { throw verifyError }
    }

    func remove(_ model: ModelDescriptor) throws {
        removedModels.append(model)
    }
}

@Suite("Диспетчер установки по семействам (CompositeModelStore)")
struct CompositeModelStoreTests {
    /// Игрушечная модель заданного семейства — сами продуктовые поля не важны, важна только
    /// маршрутизация по `family`.
    private func makeModel(family: ModelFamily, identifier: String) -> ModelDescriptor {
        ModelDescriptor(
            identifier: identifier,
            displayName: identifier,
            directoryName: identifier,
            repoRemotePath: "TestOwner/\(identifier)",
            componentPaths: [],
            approximateTotalSizeBytes: 1,
            family: family
        )
    }

    @Test("download: Parakeet-модель уходит в установщик Parakeet, а не в SenseVoice/Whisper")
    func downloadRoutesParakeetToItsInstaller() async throws {
        let parakeet = SpyModelInstalling()
        let senseVoice = SpyModelInstalling()
        let whisper = SpyModelInstalling()
        let store = CompositeModelStore(
            parakeetInstaller: parakeet, senseVoiceInstaller: senseVoice, whisperInstaller: whisper)
        let model = makeModel(family: .parakeet(.v3), identifier: "parakeet-test")

        try await store.download(model, progress: { _ in })

        #expect(parakeet.installedModels == [model])
        #expect(senseVoice.installedModels.isEmpty)
        #expect(whisper.installedModels.isEmpty)
    }

    @Test("download: SenseVoice-модель уходит в установщик SenseVoice, а не в Parakeet/Whisper")
    func downloadRoutesSenseVoiceToItsInstaller() async throws {
        let parakeet = SpyModelInstalling()
        let senseVoice = SpyModelInstalling()
        let whisper = SpyModelInstalling()
        let store = CompositeModelStore(
            parakeetInstaller: parakeet, senseVoiceInstaller: senseVoice, whisperInstaller: whisper)
        let model = makeModel(family: .senseVoice, identifier: "sensevoice-test")

        try await store.download(model, progress: { _ in })

        #expect(senseVoice.installedModels == [model])
        #expect(parakeet.installedModels.isEmpty)
        #expect(whisper.installedModels.isEmpty)
    }

    @Test("download: Whisper-модель уходит в установщик Whisper, а не в Parakeet/SenseVoice")
    func downloadRoutesWhisperToItsInstaller() async throws {
        let parakeet = SpyModelInstalling()
        let senseVoice = SpyModelInstalling()
        let whisper = SpyModelInstalling()
        let store = CompositeModelStore(
            parakeetInstaller: parakeet, senseVoiceInstaller: senseVoice, whisperInstaller: whisper)
        let model = makeModel(family: .whisper(variant: "small_216MB"), identifier: "whisper-test")

        try await store.download(model, progress: { _ in })

        #expect(whisper.installedModels == [model])
        #expect(parakeet.installedModels.isEmpty)
        #expect(senseVoice.installedModels.isEmpty)
    }

    @Test("verify и remove маршрутизируются в тот же установщик, что и download")
    func verifyAndRemoveRouteToSameInstallerAsDownload() throws {
        let parakeet = SpyModelInstalling()
        let senseVoice = SpyModelInstalling()
        let whisper = SpyModelInstalling()
        let store = CompositeModelStore(
            parakeetInstaller: parakeet, senseVoiceInstaller: senseVoice, whisperInstaller: whisper)
        let model = makeModel(family: .senseVoice, identifier: "sensevoice-verify-remove")

        try store.verify(model)
        try store.remove(model)

        #expect(senseVoice.verifiedModels == [model])
        #expect(senseVoice.removedModels == [model])
        #expect(parakeet.verifiedModels.isEmpty)
        #expect(whisper.verifiedModels.isEmpty)
    }

    @Test("installedModels: обходит переданный каталог, оставляя записи, чей verify не бросил")
    func installedModelsWalksProvidedCatalogueUsingPerFamilyVerify() {
        let parakeet = SpyModelInstalling()
        let senseVoice = SpyModelInstalling()
        senseVoice.verifyError = ModelStoreError.fileMissing(path: "/nowhere")
        let whisper = SpyModelInstalling()
        let installedParakeetModel = makeModel(family: .parakeet(.v3), identifier: "parakeet-installed")
        let missingSenseVoiceModel = makeModel(family: .senseVoice, identifier: "sensevoice-missing")
        let store = CompositeModelStore(
            knownModels: [installedParakeetModel, missingSenseVoiceModel],
            parakeetInstaller: parakeet, senseVoiceInstaller: senseVoice, whisperInstaller: whisper)

        let result = store.installedModels()

        #expect(result == [installedParakeetModel])
        #expect(senseVoice.verifiedModels == [missingSenseVoiceModel])
    }
}
