//
//  FluidRepoInstallerTests.swift
//  KekosoTests
//

import FluidAudio
import Foundation
import Testing

@testable import Kekoso

/// Установщик семейства репозиториев FluidInference (`ModelHub.download`) — на сегодня в
/// каталоге это только SenseVoiceSmall (int8), но реализация не зашивает конкретную модель:
/// маршрутизация идёт по `ModelDescriptor.family == .senseVoice`.
///
/// Сеть здесь не трогается: `install(_:progress:)` целиком уходит в FluidAudio, и проверяется
/// только то, что до сети дело не доходит на чужом семействе. Остальное — `verify`/`remove`
/// на временном каталоге во `NSTemporaryDirectory()`.
@Suite("Установщик репозиториев FluidInference (FluidRepoInstaller)")
struct FluidRepoInstallerTests {
    // MARK: - Фикстуры

    private func makeTemporaryStorage() -> (storage: ModelStorage, root: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("FluidRepoInstallerTests-\(UUID().uuidString)", isDirectory: true)
        let modelsDirectory = root.appendingPathComponent("Models.noindex", isDirectory: true)
        return (ModelStorage(baseDirectory: modelsDirectory), root)
    }

    /// Обязательные файлы SenseVoiceSmall (int8) — те же имена, которыми сверяется
    /// `SenseVoiceModels.modelsExist`, а не написанные руками заново.
    private var requiredFiles: [String] {
        [
            ModelNames.SenseVoice.preprocessorFile,
            ModelNames.SenseVoice.encoderInt8File,
            ModelNames.SenseVoice.vocabularyFile
        ]
    }

    /// Раскладывает на диске файлы модели так, будто установка уже прошла.
    ///
    /// Внутрь каждого `.mlmodelc` кладётся `coremldata.bin`: с FluidAudio 0.15.6 проверка
    /// раскладки (`ModelCache.validateCompiledModelLayout`, куда уходит `modelsExist`) считает
    /// каталог модели без этого файла повреждённым, а не установленным. Пустого каталога,
    /// которого хватало на 0.15.5, теперь недостаточно — и это правильно: ровно так выглядит
    /// оборванная загрузка, которую `verify` обязан отличать от целой установки. Содержимое
    /// по-прежнему не важно, обе проверки структурные.
    private func layOutFiles(_ names: [String], in directory: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in names {
            let path = directory.appendingPathComponent(name)
            if name.hasSuffix(".mlmodelc") {
                try fileManager.createDirectory(at: path, withIntermediateDirectories: true)
                try Data("stub".utf8).write(to: path.appendingPathComponent("coremldata.bin"))
            } else {
                try Data("stub".utf8).write(to: path)
            }
        }
    }

    private func modelDirectory(_ storage: ModelStorage, _ model: ModelDescriptor) -> URL {
        storage.modelsDirectoryURL.appendingPathComponent(model.directoryName)
    }

    // MARK: - verify

    @Test("verify на пустом каталоге сообщает об отсутствующих файлах, а не о пустом успехе")
    func verifyFailsOnEmptyDirectory() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let installer = FluidRepoInstaller(storage: storage)

        #expect(throws: ModelStoreError.self) {
            try installer.verify(.senseVoiceSmallInt8)
        }
    }

    @Test("verify проходит на полной раскладке SenseVoiceSmall int8")
    func verifySucceeds() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.senseVoiceSmallInt8
        try layOutFiles(requiredFiles, in: modelDirectory(storage, model))

        try FluidRepoInstaller(storage: storage).verify(model)
    }

    /// Отличает полную установку от «наполовину удалённой руками» — недостаточно, чтобы каталог
    /// существовал, отсутствие любого обязательного файла обязано быть замечено.
    @Test("verify замечает частично удалённую руками установку")
    func verifyFailsOnPartiallyRemovedInstall() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.senseVoiceSmallInt8
        let directory = modelDirectory(storage, model)
        try layOutFiles(requiredFiles, in: directory)
        try FileManager.default.removeItem(at: directory.appendingPathComponent(ModelNames.SenseVoice.vocabularyFile))

        #expect(throws: ModelStoreError.self) {
            try FluidRepoInstaller(storage: storage).verify(model)
        }
    }

    /// Ловушка `to:` у `ModelHub.download`: параметр — родительский каталог, к которому сам
    /// вызов дописывает `repo.folderName`. Модель обязана лежать в
    /// `Models.noindex/<directoryName>`, а не уровнем выше — иначе она де-факто потеряла бы
    /// суффикс `.noindex`, на котором держится исключение из Spotlight.
    @Test("модель ищется внутри Models.noindex, а не уровнем выше")
    func verifyLooksInsideNoindexDirectory() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.senseVoiceSmallInt8
        let oneLevelUp = storage.modelsDirectoryURL
            .deletingLastPathComponent()
            .appendingPathComponent(model.directoryName)
        try layOutFiles(requiredFiles, in: oneLevelUp)

        #expect(throws: ModelStoreError.self) {
            try FluidRepoInstaller(storage: storage).verify(model)
        }
    }

    // MARK: - remove

    @Test("remove на отсутствующем каталоге не бросает — повторное удаление безопасно")
    func removeIsIdempotent() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        try FluidRepoInstaller(storage: storage).remove(.senseVoiceSmallInt8)
    }

    @Test("remove сносит каталог установленной модели")
    func removeDeletesInstalledModel() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.senseVoiceSmallInt8
        let directory = modelDirectory(storage, model)
        try layOutFiles(requiredFiles, in: directory)

        try FluidRepoInstaller(storage: storage).remove(model)

        #expect(FileManager.default.fileExists(atPath: directory.path) == false)
    }

    // MARK: - чужое семейство

    /// Диспетчер (`CompositeModelStore`) обязан маршрутизировать по семейству, но установщик
    /// не полагается на его добросовестность: чужая модель — внятная ошибка, а не попытка
    /// скачать Parakeet вызовом `ModelHub.download`.
    @Test("модель чужого семейства отвергается с внятной ошибкой, а не молча качается")
    func installRejectsForeignFamily() async throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        await #expect(throws: ModelInstallingError.unsupportedFamily(
            modelIdentifier: ModelDescriptor.parakeetTDTv3Int8Catalogued.identifier
        )) {
            try await FluidRepoInstaller(storage: storage).install(.parakeetTDTv3Int8Catalogued) { _ in }
        }
    }

    @Test("verify чужого семейства тоже отвергается")
    func verifyRejectsForeignFamily() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(throws: ModelInstallingError.self) {
            try FluidRepoInstaller(storage: storage).verify(.parakeetTDTv3Int8Catalogued)
        }
    }
}
