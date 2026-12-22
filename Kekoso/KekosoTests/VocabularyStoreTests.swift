//
//  VocabularyStoreTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

@Suite("Хранилище словаря (VocabularyStore)")
struct VocabularyStoreTests {
    /// Временное окружение одного теста: хранилище на временном файле и корневой каталог,
    /// который тест обязан за собой убрать. Реальный `~/Library/Application Support`
    /// в тестах не трогаем.
    private struct TemporaryStore {
        let store: VocabularyStore
        let root: URL
        let fileURL: URL
    }

    private func makeTemporaryStore() -> TemporaryStore {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("VocabularyStoreTests-\(UUID().uuidString)", isDirectory: true)
        let fileURL = root.appendingPathComponent("vocabulary.json", isDirectory: false)
        return TemporaryStore(store: VocabularyStore(fileURL: fileURL), root: root, fileURL: fileURL)
    }

    private func makeEntries() -> [VocabularyEntry] {
        [
            VocabularyEntry(
                word: "кекосо",
                replacement: "Kekoso",
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                source: .manual
            ),
            VocabularyEntry(
                word: "Swift",
                createdAt: Date(timeIntervalSince1970: 1_700_000_100),
                source: .imported
            )
        ]
    }

    /// Спрашивает диск честно: `URL` кэширует resource values внутри себя, и кэш переживает
    /// копирование значения — состояние файла нельзя проверять тем же `URL`, которым его
    /// меняли (записанный анти-паттерн проекта). Поэтому путь и только путь, а `URL`
    /// создаётся заново на каждый вопрос.
    private func rawContents(atPath path: String) -> Data? {
        try? Data(contentsOf: URL(fileURLWithPath: path))
    }

    /// Номер инода файла — то, чем атомарная запись отличается от записи «на месте»:
    /// `Data.write(options: .atomic)` пишет во временный файл рядом и делает `rename` поверх,
    /// то есть подменяет инод; запись в открытый файл его сохраняет.
    private func inode(atPath path: String) -> UInt64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else {
            return nil
        }
        return (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    @Test("replaceAll и load на временном каталоге дают тот же массив")
    func replaceAllThenLoadReturnsSameEntries() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        defer { try? FileManager.default.removeItem(at: environment.root) }
        let entries = makeEntries()

        // Предусловие: до записи словарь действительно пуст, иначе финальное утверждение
        // прошло бы и на вызове, который ничего не сделал.
        #expect(try store.load().entries.isEmpty)

        try store.replaceAll(entries)

        let loaded = try store.load()
        #expect(loaded.entries == entries)
        // Чтение целого файла обязано сообщать «потерь нет». Без этой проверки `skippedCount`
        // мог бы оказаться константой, и тест про потерю ниже прошёл бы на сломанном коде.
        #expect(loaded.skippedCount == 0)
        #expect(loaded.hasSkippedEntries == false)
    }

    @Test("словарь переживает перезапуск: новый экземпляр на том же файле читает то же самое")
    func entriesSurviveRestart() throws {
        let environment = makeTemporaryStore()
        defer { try? FileManager.default.removeItem(at: environment.root) }
        let entries = makeEntries()
        try environment.store.replaceAll(entries)

        // Имитация перезапуска приложения — новый экземпляр хранилища на том же пути.
        let restarted = VocabularyStore(fileURL: URL(fileURLWithPath: environment.fileURL.path))

        #expect(try restarted.load().entries == entries)
    }

    @Test("отсутствующий файл — пустой словарь, а не ошибка (R28)")
    func missingFileLoadsEmptyWithoutThrowing() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        defer { try? FileManager.default.removeItem(at: environment.root) }

        // Предусловие: файла на диске действительно нет — спрашиваем диск, а не `URL`.
        #expect(FileManager.default.fileExists(atPath: environment.fileURL.path) == false)

        let loaded = try store.load()
        #expect(loaded.entries.isEmpty)
        // «Файла ещё нет» — не потеря: первый запуск обязан отличаться от «прочитали не всё»,
        // иначе экран показал бы предупреждение о потере всем, у кого словаря пока нет.
        #expect(loaded.skippedCount == 0)
    }

    @Test("повреждённый файл — ошибка, а не тихая пустота: иначе replaceAll затрёт остатки")
    func corruptedFileThrowsInsteadOfLyingEmpty() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        defer { try? FileManager.default.removeItem(at: environment.root) }
        try FileManager.default.createDirectory(at: environment.root, withIntermediateDirectories: true)
        // Не JSON вообще и даже не UTF-8 — самое грубое повреждение, какое встречается
        // после аварийного завершения или сбоя диска.
        try Data([0xFF, 0xFE, 0x00, 0x41, 0x7B]).write(to: environment.fileURL)

        // Предусловие: на диске лежат байты, то есть путь чтения точно не «файла нет».
        // Без него утверждение ниже прошло бы и на пустом каталоге.
        #expect(rawContents(atPath: environment.fileURL.path)?.isEmpty == false)

        #expect(throws: VocabularyStoreError.fileCorrupted) {
            try store.load()
        }
    }

    @Test("повреждённый файл не роняет приложение при фейл-софте вызывающей стороны (R28, AC20)")
    func corruptedFileIsSurvivableWithTryOptional() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        defer { try? FileManager.default.removeItem(at: environment.root) }
        try FileManager.default.createDirectory(at: environment.root, withIntermediateDirectories: true)
        try Data([0xFF, 0xFE, 0x00, 0x41, 0x7B]).write(to: environment.fileURL)

        // Так словарь собирается в `AppEnvironment`: фейл-софт делает вызывающая сторона,
        // и делает осознанно. R28/AC20 адресованы приложению, а не хранилищу — приложение
        // обязано запуститься и продиктовать, хранилище обязано не соврать.
        let entries = (try? store.load())?.entries ?? []

        #expect(entries.isEmpty)
    }

    @Test("одна невалидная запись не выкидывает остальные и не теряется молча (R29)")
    func brokenEntryDoesNotDiscardTheRest() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        defer { try? FileManager.default.removeItem(at: environment.root) }
        try FileManager.default.createDirectory(at: environment.root, withIntermediateDirectories: true)
        let first = VocabularyEntry(
            word: "кекосо",
            replacement: "Kekoso",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            source: .manual
        )
        let third = VocabularyEntry(
            word: "Swift",
            createdAt: Date(timeIntervalSince1970: 1_700_000_200),
            source: nil
        )
        // У второго элемента `word` числом вместо строки — валидный JSON, невалидная запись.
        let json = """
        [
          {"id":"\(first.id.uuidString)","word":"кекосо","replacement":"Kekoso",\
        "createdAt":1700000000,"source":"manual"},
          {"id":"\(UUID().uuidString)","word":42,"replacement":"мусор","createdAt":1700000100},
          {"id":"\(third.id.uuidString)","word":"Swift","replacement":"","createdAt":1700000200}
        ]
        """
        try Data(json.utf8).write(to: environment.fileURL)

        let loaded = try store.load()

        #expect(loaded.entries == [first, third])
        // Главное здесь — вторая половина правды. Раньше о пропуске знал только лог, наружу
        // уходил урезанный массив, и первая же правка любого другого слова заставляла экран
        // позвать `replaceAll` — испорченная запись, которую ещё можно было вытащить текстовым
        // редактором, исчезала навсегда и молча. Число потерянных — то, чем экран это
        // предотвращает (см. `VocabularyView.persist(_:message:)`).
        #expect(loaded.skippedCount == 1)
        #expect(loaded.hasSkippedEntries)
    }

    @Test("считаются все потерянные записи, а не факт потери")
    func skippedCountReportsEveryLostEntry() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        defer { try? FileManager.default.removeItem(at: environment.root) }
        try FileManager.default.createDirectory(at: environment.root, withIntermediateDirectories: true)
        let survivor = VocabularyEntry(
            word: "Swift",
            createdAt: Date(timeIntervalSince1970: 1_700_000_200),
            source: nil
        )
        // Две испорченные записи из трёх: `word` числом и запись вообще без обязательных полей.
        let json = """
        [
          {"id":"\(UUID().uuidString)","word":42,"replacement":"мусор","createdAt":1700000100},
          {"id":"\(survivor.id.uuidString)","word":"Swift","replacement":"","createdAt":1700000200},
          {"replacement":"тоже мусор"}
        ]
        """
        try Data(json.utf8).write(to: environment.fileURL)

        let loaded = try store.load()

        // Ровно две, а не «больше нуля»: человеку показывается число, и «одну не прочитали»
        // вместо «двух» — это уже враньё о его данных.
        #expect(loaded.entries == [survivor])
        #expect(loaded.skippedCount == 2)
    }

    @Test("replaceAll атомарен: на диске либо прежнее содержимое, либо новое, но не половина")
    func replaceAllIsAtomic() throws {
        let environment = makeTemporaryStore()
        let store = environment.store
        defer { try? FileManager.default.removeItem(at: environment.root) }
        let old = makeEntries()
        try store.replaceAll(old)
        let path = environment.fileURL.path
        let inodeBefore = inode(atPath: path)
        let contentsBefore = rawContents(atPath: path)

        // Предусловие: на диске лежит именно прежний словарь, и он отличается от нового —
        // без этого утверждение «содержимое цельное» прошло бы и на пустой операции.
        #expect(inodeBefore != nil)
        #expect(try store.load().entries == old)

        let new = [VocabularyEntry(
            word: "парakeet",
            replacement: "Parakeet",
            createdAt: Date(timeIntervalSince1970: 1_700_000_300),
            source: .manual
        )]
        try store.replaceAll(new)

        let contentsAfter = rawContents(atPath: path)
        // Подменённый инод — наблюдаемый след атомарной записи: старый файл заменён целиком,
        // а не переписан на месте, поэтому читатель, открывший его до записи, видит цельный
        // прежний снимок, а прерывание посреди операции не оставляет обрезанного файла.
        #expect(inode(atPath: path) != inodeBefore)
        #expect(contentsAfter != contentsBefore)
        // И содержимое на диске — цельный новый словарь, а не его часть.
        #expect(try store.load().entries == new)
    }

    /// Подменяет системный каталог Application Support на временный: путь по умолчанию нужно
    /// проверить, ни разу не тронув настоящий домашний каталог.
    private final class BaseDirectoryStub: FileManager {
        let base: URL

        init(base: URL) {
            self.base = base
            super.init()
        }

        override func url(
            for directory: FileManager.SearchPathDirectory,
            in domain: FileManager.SearchPathDomainMask,
            appropriateFor url: URL?,
            create shouldCreate: Bool
        ) throws -> URL {
            base
        }
    }

    /// Стаб, у которого системного каталога нет: `url(for:…)` бросает. Так `FileManager`
    /// ведёт себя, когда Application Support не создать, — единственный случай, ради которого
    /// `VocabularyStore.init(fileManager:)` вообще умеет бросать.
    private final class UnavailableBaseDirectoryStub: FileManager {
        override func url(
            for directory: FileManager.SearchPathDirectory,
            in domain: FileManager.SearchPathDomainMask,
            appropriateFor url: URL?,
            create shouldCreate: Bool
        ) throws -> URL {
            throw CocoaError(.fileReadNoSuchFile)
        }
    }

    @Test("недоступный Application Support — бросок, а не путь в никуда")
    func unavailableBaseDirectoryThrows() {
        let fileManager = UnavailableBaseDirectoryStub()

        // Предусловие: стаб действительно отказывает. Без него тест прошёл бы и на стабе,
        // который молча отдаёт валидный путь, — то есть проверял бы не тот путь исполнения.
        #expect(throws: (any Error).self) {
            try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        }

        // Хранилище обязано именно бросить: собранный «на всякий случай» путь означал бы, что
        // первый же `replaceAll` пишет словарь человека неизвестно куда — или молча никуда.
        #expect(throws: VocabularyStoreError.baseDirectoryUnavailable) {
            try VocabularyStore(fileManager: fileManager)
        }
    }

    @Test("отказ fsync не выдаётся за отказ записи: файл уже на диске")
    func fsyncFailureStaysInTheLog() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("VocabularyStoreTests-Fsync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("vocabulary.json", isDirectory: false)
        // Шов подтверждения записи отказывает всегда — уронить настоящий `fsync` уже после
        // успешного `rename` файловая система тесту не даёт. Сам `fsync` теперь уходит в
        // фоновую задачу, поэтому тест не ждёт его и не может ждать: проверяется контракт
        // `replaceAll` — наружу не уходит ничего, данные на диске.
        let store = VocabularyStore(fileURL: fileURL, synchronize: { _ in throw CocoaError(.fileWriteUnknown) })
        let entries = makeEntries()

        // Наружу не уходит ничего: `rename` к этому моменту уже прошёл, и «Couldn’t save your
        // vocabulary… Your words on disk are unchanged» было бы прямым враньём о данных
        // человека — файл обновлён.
        #expect(throws: Never.self) {
            try store.replaceAll(entries)
        }

        // И это не «ошибку проглотили вместе с данными»: словарь действительно на диске.
        // Читаем свежим `URL` и новым экземпляром — тем же, которым его писали, спрашивать
        // нельзя (`URL` кэширует resource values).
        let restarted = VocabularyStore(fileURL: URL(fileURLWithPath: fileURL.path))
        #expect(try restarted.load().entries == entries)
    }

    @Test("отказ записи пробрасывается наружу, а не проглатывается")
    func replaceAllPropagatesWriteFailure() throws {
        // Каталог словаря подменён обычным файлом: `vocabulary.json` оказывается «внутри»
        // файла, и запись отказывает на уровне файловой системы (ENOTDIR). Так же выглядит
        // реальная беда — том отключили, права отняли: диск отказал уже после того, как
        // человек нажал сохранить.
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("VocabularyStoreTests-NotADir-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("не каталог".utf8).write(to: root)
        let fileURL = root.appendingPathComponent("vocabulary.json", isDirectory: false)
        let store = VocabularyStore(fileURL: fileURL)

        // Предусловие: на месте каталога лежит именно файл. Иначе запись прошла бы успешно,
        // и `#expect(throws:)` ниже поймал бы не отказ диска, а собственную ошибку теста.
        var isDirectory: ObjCBool = true
        #expect(FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue == false)

        #expect(throws: (any Error).self) {
            try store.replaceAll(makeEntries())
        }

        // И ничего не появилось на диске: молчаливого «сохранили куда-то» быть не должно.
        #expect(FileManager.default.fileExists(atPath: fileURL.path) == false)
    }

    @Test("путь по умолчанию лежит внутри Application Support/<bundleID>/ и никуда наружу (R26)")
    func defaultPathStaysInsideApplicationSupport() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("VocabularyStoreTests-AppSupport-\(UUID().uuidString)", isDirectory: true)
        let bundleID = Bundle.main.bundleIdentifier ?? "app.kekoso.Kekoso"

        let store = try VocabularyStore(fileManager: BaseDirectoryStub(base: base))

        let expected = base
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("vocabulary.json", isDirectory: false)
        #expect(store.fileURL.path == expected.path)
        #expect(store.fileURL.deletingLastPathComponent().lastPathComponent == bundleID)
        #expect(store.fileURL.path.contains("..") == false)
        // Создание хранилища не имеет права ничего писать на диск — файл появляется только
        // при первом `replaceAll`.
        #expect(FileManager.default.fileExists(atPath: base.path) == false)
    }
}
