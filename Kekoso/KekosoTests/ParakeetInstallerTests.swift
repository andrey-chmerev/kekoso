//
//  ParakeetInstallerTests.swift
//  KekosoTests
//

import FluidAudio
import Foundation
import Testing

@testable import Kekoso

/// Установщик семейства Parakeet — то, что осталось «нашим» после переезда байтов в
/// `AsrModels.download`: выбор версии по `ModelDescriptor.family`, структурная проверка,
/// идемпотентное удаление и путь модели на диске.
///
/// Сеть и реальные сотни мегабайт здесь не трогаются: `install(_:progress:)` целиком уходит
/// в FluidAudio, и проверять в юнит-тесте нечего кроме того, что до неё дело не доходит на
/// чужом семействе. Всё остальное — на временном каталоге во `NSTemporaryDirectory()`.
@Suite("Установщик Parakeet (ParakeetInstaller)")
struct ParakeetInstallerTests {
    // MARK: - Фикстуры

    private func makeTemporaryStorage() -> (storage: ModelStorage, root: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ParakeetInstallerTests-\(UUID().uuidString)", isDirectory: true)
        let modelsDirectory = root.appendingPathComponent("Models.noindex", isDirectory: true)
        return (ModelStorage(baseDirectory: modelsDirectory), root)
    }

    /// Обязательные файлы Parakeet v3 (int8) — имена берутся у FluidAudio, а не пишутся руками:
    /// ими же сверяется `AsrModels.modelsExist`.
    private var requiredFilesV3: [String] {
        [
            ModelNames.ASR.preprocessorFile,
            ParakeetEncoderPrecision.int8.encoderFileName,
            ModelNames.ASR.decoderFile,
            ModelNames.ASR.jointV3File,
            ModelNames.ASR.vocabularyFile
        ]
    }

    /// Обязательные файлы Parakeet TDT-CTC 110M: у неё препроцессор совмещён с энкодером
    /// (`hasFusedEncoder`), отдельного `Encoder.mlmodelc` нет, а joint — не v3-вариант.
    private var requiredFilesFused: [String] {
        [
            ModelNames.ASR.preprocessorFile,
            ModelNames.ASR.decoderFile,
            ModelNames.ASR.jointFile,
            ModelNames.ASR.vocabularyFile
        ]
    }

    /// Раскладывает на диске файлы модели так, будто установка уже прошла. Содержимое не важно:
    /// и `modelsExist`, и `verify` — структурные проверки.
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
        let installer = ParakeetInstaller(storage: storage)

        #expect(throws: ModelStoreError.self) {
            try installer.verify(.parakeetTDTv3Int8Catalogued)
        }
    }

    @Test("verify проходит на полной раскладке Parakeet v3")
    func verifySucceedsForV3() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.parakeetTDTv3Int8Catalogued
        try layOutFiles(requiredFilesV3, in: modelDirectory(storage, model))

        try ParakeetInstaller(storage: storage).verify(model)
    }

    @Test("verify берёт версию из family: у 110M нет отдельного энкодера, и это не мешает")
    func verifySucceedsForFusedVariant() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.parakeetTdtCtc110m
        try layOutFiles(requiredFilesFused, in: modelDirectory(storage, model))

        try ParakeetInstaller(storage: storage).verify(model)
    }

    /// Если бы версия была зашита в установщик, а не бралась из `family`, этот тест прошёл бы
    /// молча: набор v3 не содержит `Joint.mlmodelc`, которого 110M требует.
    @Test("раскладка v3 не считается установленной 110M — версия действительно из family")
    func verifyDistinguishesVersions() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.parakeetTdtCtc110m
        try layOutFiles(requiredFilesV3, in: modelDirectory(storage, model))

        #expect(throws: ModelStoreError.self) {
            try ParakeetInstaller(storage: storage).verify(model)
        }
    }

    /// Ловушка `to:` у `AsrModels.download` (Pitfall 2): модель обязана лежать в
    /// `Models.noindex/<directoryName>`, а не уровнем выше — на суффиксе `.noindex` держится
    /// исключение из Spotlight.
    @Test("модель ищется внутри Models.noindex, а не уровнем выше")
    func verifyLooksInsideNoindexDirectory() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.parakeetTDTv3Int8Catalogued
        let oneLevelUp = storage.modelsDirectoryURL
            .deletingLastPathComponent()
            .appendingPathComponent(model.directoryName)
        try layOutFiles(requiredFilesV3, in: oneLevelUp)

        #expect(throws: ModelStoreError.self) {
            try ParakeetInstaller(storage: storage).verify(model)
        }
    }

    // MARK: - remove

    @Test("remove на отсутствующем каталоге не бросает — повторное удаление безопасно")
    func removeIsIdempotent() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        try ParakeetInstaller(storage: storage).remove(.parakeetTDTv3Int8Catalogued)
    }

    @Test("remove сносит каталог установленной модели")
    func removeDeletesInstalledModel() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.parakeetTDTv3Int8Catalogued
        let directory = modelDirectory(storage, model)
        try layOutFiles(requiredFilesV3, in: directory)

        try ParakeetInstaller(storage: storage).remove(model)

        #expect(FileManager.default.fileExists(atPath: directory.path) == false)
    }

    // MARK: - чужое семейство

    /// Диспетчер (`CompositeModelStore`) обязан маршрутизировать по семейству, но установщик
    /// не полагается на его добросовестность: чужая модель — внятная ошибка, а не попытка
    /// скачать Whisper загрузчиком Parakeet.
    @Test("модель чужого семейства отвергается с внятной ошибкой, а не молча качается")
    func installRejectsForeignFamily() async throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        await #expect(throws: ModelInstallingError.unsupportedFamily(
            modelIdentifier: ModelDescriptor.whisperSmall.identifier
        )) {
            try await ParakeetInstaller(storage: storage).install(.whisperSmall) { _ in }
        }
    }

    @Test("verify чужого семейства тоже отвергается")
    func verifyRejectsForeignFamily() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(throws: ModelInstallingError.self) {
            try ParakeetInstaller(storage: storage).verify(.senseVoiceSmallInt8)
        }
    }
}
