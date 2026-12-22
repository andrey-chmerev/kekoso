//
//  ModelStorageTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

@Suite("Каталог хранения моделей (ModelStorage)")
struct ModelStorageTests {
    /// Создаёт хранилище на временном каталоге внутри `NSTemporaryDirectory()` — реальный
    /// `~/Library/Application Support` в тестах не трогаем. Возвращает пару (хранилище, корень
    /// для последующей уборки).
    private func makeTemporaryStorage() -> (storage: ModelStorage, root: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ModelStorageTests-\(UUID().uuidString)", isDirectory: true)
        let modelsDirectory = root.appendingPathComponent("Models.noindex", isDirectory: true)
        return (ModelStorage(baseDirectory: modelsDirectory), root)
    }

    /// Читает `isExcludedFromBackup` **с диска**, а не из кэша `URL`.
    ///
    /// `URL` кэширует resource values внутри себя, и кэш переживает копирование значения:
    /// `setResourceValues` на копии может оставить своё значение видимым и в исходном URL, а
    /// последующее `resourceValues(forKeys:)` вернёт его вместо настоящего состояния файла.
    /// Для этого сьюта это не теоретическая тонкость: тест ниже сбрасывает флаг через копию
    /// каталога, а потом проверяет, что хранилище выставило его заново, — и читал он при этом
    /// то кэш, то диск, как повезёт.
    ///
    /// Цена ошибки — не мигающий прогон, а **пропущенный регресс**: при полностью отключённом
    /// `reapplyBackupExclusion()` прежняя проверка проходила примерно в половине прогонов.
    /// Поэтому значение читается по свежесозданному `URL(fileURLWithPath:)` — у него кэша нет
    /// по построению, и вопрос «что сейчас на диске» задаётся честно.
    ///
    /// Возвращает `nil`, когда флага на каталоге нет вовсе: снятие флага удаляет атрибут, а не
    /// записывает в него `false`, и «нет атрибута» приходит то как `nil`, то как `false`.
    /// Поэтому отсутствие исключения проверяется как `!= true`, а не сравнением с `false`.
    private func isExcludedFromBackupOnDisk(_ directory: URL) throws -> Bool? {
        let freshURL = URL(fileURLWithPath: directory.path)
        return try freshURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
    }

    @Test("каталог создаётся с суффиксом .noindex в имени")
    func createsDirectoryWithNoindexSuffix() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        let created = try storage.createDirectoryIfNeeded()

        #expect(created.lastPathComponent == "Models.noindex")
        #expect(FileManager.default.fileExists(atPath: created.path))
    }

    @Test("после создания каталог исключён из Time Machine")
    func excludesFromBackupAfterCreation() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        let created = try storage.createDirectoryIfNeeded()

        #expect(try isExcludedFromBackupOnDisk(created) == true)
    }

    @Test("флаг исключения из Time Machine выставляется заново после записи в каталог")
    func reappliesBackupExclusionAfterWrite() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        // Каталог создаётся напрямую, в обход `createDirectoryIfNeeded()`, — именно чтобы
        // флага на нём не было НИКОГДА. Прежняя версия теста сначала ставила флаг, потом
        // снимала его и проверяла, что снятие видно на диске, — и вот это предусловие
        // оказалось недетерминированным: снятие атрибута иногда не успевало проявиться, тест
        // падал с «флаг не сброшен», хотя проверял совсем другое. Состояние «флага не было»
        // достижимо без единой гонки, а проверяемое поведение от этого не меняется:
        // `reapplyBackupExclusion()` обязана выставить флаг на каталоге, который его не несёт.
        let directory = storage.modelsDirectoryURL
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(try isExcludedFromBackupOnDisk(directory) != true, "каталог не должен нести флаг до вызова")

        // Файл в каталоге — тот самый случай из Pitfall 34, ради которого метод и существует:
        // флаг сбрасывается файловыми операциями, и его выставляют заново уже после записи.
        try Data("stub".utf8).write(to: directory.appendingPathComponent("model.bin"))

        try storage.reapplyBackupExclusion()

        #expect(try isExcludedFromBackupOnDisk(directory) == true)
    }

    @Test("ensureFreeSpace бросает ошибку при нехватке места на диске")
    func ensureFreeSpaceThrowsWhenInsufficient() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        try storage.createDirectoryIfNeeded()

        // Запрашиваем заведомо недостижимый объём (петабайт), чтобы гарантированно
        // получить ошибку независимо от реального свободного места на машине сборки.
        let impossibleSize: Int64 = Int64.max / 2

        #expect(throws: ModelStorageError.self) {
            try storage.ensureFreeSpace(impossibleSize)
        }
    }

    @Test("ensureFreeSpace не бросает ошибку при разумном требовании места")
    func ensureFreeSpaceSucceedsForSmallRequirement() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        try storage.createDirectoryIfNeeded()

        // Один килобайт должен быть доступен практически на любой машине сборки.
        try storage.ensureFreeSpace(1024)
    }

    @Test("модель URL хранилища по умолчанию указывает на <bundle id>/Models.noindex")
    func defaultStoragePointsAtExpectedSubpath() throws {
        let storage = try ModelStorage()

        // Идентификатор берётся у бандла, а не пишется строкой: у Debug-конфигурации он
        // свой (`app.kekoso.Kekoso.debug`), чтобы сборки из Xcode не делили с установленной
        // копией ни разрешения, ни данные. Проверяется здесь раскладка каталога, а не то,
        // в какой конфигурации идёт прогон.
        let bundleID = try #require(Bundle.main.bundleIdentifier)
        let components = storage.modelsDirectoryURL.pathComponents
        #expect(components.contains(bundleID))
        #expect(storage.modelsDirectoryURL.lastPathComponent == "Models.noindex")
    }

    // MARK: - Вес библиотеки (R14, AC13)

    @Test("занятый объём библиотеки — сумма фактического allocated size файлов внутри каталога")
    func installedLibrarySizeBytesSumsActualFileSizes() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        let directory = try storage.createDirectoryIfNeeded()
        // Модель на диске — бандл-директория, а не одинокий файл (Pitfall: .mlmodelc — это
        // директория), поэтому кладём файл внутрь подкаталога, а не только на верхний уровень.
        let modelDirectory = directory.appendingPathComponent("some-model.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)

        let fileInsideBundle = modelDirectory.appendingPathComponent("weights.bin")
        let fileAtTopLevel = directory.appendingPathComponent("manifest.json")
        try Data(repeating: 0, count: 20_000).write(to: fileInsideBundle)
        try Data(repeating: 0, count: 3_000).write(to: fileAtTopLevel)

        // Ожидание считаем той же самой характеристикой (`.totalFileAllocatedSizeKey`), а не
        // длиной данных: реальный занятый объём округляется по блокам файловой системы и не
        // совпадает с количеством записанных байт напрямую.
        let expected = try [fileInsideBundle, fileAtTopLevel].reduce(Int64(0)) { sum, url in
            let values = try url.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
            return sum + Int64(values.totalFileAllocatedSize ?? 0)
        }

        let actual = try storage.installedLibrarySizeBytes()

        #expect(actual == expected)
    }

    @Test("пустая или ещё не созданная библиотека — 0 байт, а не ошибка")
    func installedLibrarySizeBytesIsZeroWhenLibraryIsEmpty() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        // Каталог намеренно не создаём — проверяем поведение до первой установки модели.
        let actual = try storage.installedLibrarySizeBytes()

        #expect(actual == 0)
    }
}
