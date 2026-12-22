//
//  ModelStorage.swift
//  Kekoso
//

import Foundation

/// Ошибки хранилища моделей распознавания речи.
enum ModelStorageError: Error, Equatable {
    /// Не удалось создать или найти базовый каталог (например, Application Support недоступен).
    case baseDirectoryUnavailable

    /// На диске недостаточно свободного места для загрузки модели.
    /// `required` и `available` — в байтах.
    case insufficientDiskSpace(required: Int64, available: Int64)
}

/// Каталог для хранения моделей распознавания речи, исключённый из Time Machine и Spotlight.
///
/// Каталог создаётся с суффиксом `.noindex` в имени — это единственный работающий способ
/// исключить его из индексации Spotlight (флаг `.metadata_never_index` больше не работает).
/// Исключение из Time Machine делается через `isExcludedFromBackupKey`, который нужно
/// выставлять заново после каждой записи в каталог, так как файловые операции его сбрасывают.
nonisolated struct ModelStorage: Sendable {
    /// Запас поверх размера модели, чтобы не упереться в диск впритык.
    static let freeSpaceBuffer: Int64 = 100 * 1024 * 1024

    /// `nonisolated(unsafe)`, потому что `FileManager` не помечен `Sendable`, а этот тип —
    /// помечен. Обход безопасен по двум причинам: `FileManager.default` документирован как
    /// потокобезопасный для файловых операций, а подменённые в тестах экземпляры не покидают
    /// свой тест. Единственное изменяемое состояние типа — `delegate` — здесь не трогается
    /// никогда. Точка правды по этому решению для всех хранилищ проекта: остальные типы с
    /// таким же свойством ссылаются сюда.
    private nonisolated(unsafe) let fileManager: FileManager

    /// Базовый каталог для конкретного экземпляра хранилища. Позволяет подменять корень
    /// в тестах, не трогая реальный Application Support.
    let baseDirectory: URL

    /// Создаёт хранилище с базовым каталогом по умолчанию:
    /// `~/Library/Application Support/app.kekoso.Kekoso/Models.noindex/`.
    ///
    /// - Throws: `ModelStorageError.baseDirectoryUnavailable`, если системный каталог
    ///   Application Support недоступен.
    init(fileManager: FileManager = .default) throws {
        guard let appSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            throw ModelStorageError.baseDirectoryUnavailable
        }

        let bundleID = Bundle.main.bundleIdentifier ?? "app.kekoso.Kekoso"
        self.fileManager = fileManager
        self.baseDirectory = appSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("Models.noindex", isDirectory: true)
    }

    /// Создаёт хранилище с явно заданным базовым каталогом (для тестов на временном каталоге).
    init(baseDirectory: URL, fileManager: FileManager = .default) {
        self.baseDirectory = baseDirectory
        self.fileManager = fileManager
    }

    /// URL каталога моделей. Не создаёт каталог — только формирует путь.
    var modelsDirectoryURL: URL {
        baseDirectory
    }

    /// Создаёт каталог моделей при необходимости и выставляет на него флаг исключения
    /// из Time Machine. Возвращает URL созданного каталога.
    @discardableResult
    func createDirectoryIfNeeded() throws -> URL {
        if !fileManager.fileExists(atPath: baseDirectory.path) {
            try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        }
        try excludeFromBackup(baseDirectory)
        return baseDirectory
    }

    /// Заново выставляет `isExcludedFromBackupKey` на каталоге моделей.
    ///
    /// Нужно вызывать после каждой записи файла в каталог — флаг сбрасывается
    /// файловыми операциями (см. Pitfall 34).
    func reapplyBackupExclusion() throws {
        try excludeFromBackup(baseDirectory)
    }

    private func excludeFromBackup(_ url: URL) throws {
        var mutableURL = url
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try mutableURL.setResourceValues(resourceValues)
    }

    /// Проверяет, что на томе, где расположен каталог моделей, достаточно свободного места
    /// для загрузки `modelSizeBytes` (с запасом `freeSpaceBuffer`).
    ///
    /// Аргумент обязателен, а не имеет дефолта: у прежнего значения по умолчанию (размер
    /// одной конкретной модели, Parakeet v3 int8, ≈483 МБ) не было отношения к тому, какая
    /// модель на самом деле качается, — для библиотеки из пяти моделей разного веса такая
    /// проверка молчаливо сверялась бы не с тем размером. `volumeAvailableCapacityForImportantUsage`
    /// уже отражает реальное свободное место на томе — то есть учитывает и то, что фактически
    /// занято ранее установленными моделями библиотеки, отдельно суммировать их размер здесь
    /// незачем (см. `installedLibrarySizeBytes()` — она нужна для отображения суммарного веса
    /// в шапке раздела, а не для этой арифметики).
    ///
    /// - Throws: `ModelStorageError.insufficientDiskSpace`, если места не хватает.
    func ensureFreeSpace(_ modelSizeBytes: Int64) throws {
        let required = modelSizeBytes + Self.freeSpaceBuffer

        let checkURL = fileManager.fileExists(atPath: baseDirectory.path)
            ? baseDirectory
            : baseDirectory.deletingLastPathComponent()

        let values = try checkURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let available = values.volumeAvailableCapacityForImportantUsage ?? 0

        if available < required {
            throw ModelStorageError.insufficientDiskSpace(required: required, available: available)
        }
    }

    /// Фактически занятый на диске объём всей библиотеки моделей — сумма allocated size
    /// каждого файла внутри каталога `Models.noindex` (R14, AC13).
    ///
    /// Считается через `.totalFileAllocatedSizeKey`, а не логический размер файла: модели
    /// разложены `.mlmodelc`-бандлами (директориями с внутренними файлами), и логический размер
    /// не совпал бы с реально занятым местом на диске.
    ///
    /// Ещё не созданный или пустой каталог — 0 байт, а не ошибка: библиотека без единой
    /// установленной модели легитимное состояние, а не повод падать.
    func installedLibrarySizeBytes() throws -> Int64 {
        guard fileManager.fileExists(atPath: baseDirectory.path) else { return 0 }

        guard let enumerator = fileManager.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isDirectoryKey]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isDirectoryKey])
            guard values.isDirectory != true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
