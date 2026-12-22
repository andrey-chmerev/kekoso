//
//  VocabularyStore.swift
//  Kekoso
//

import Foundation
import os

/// Ошибки хранилища словаря.
nonisolated enum VocabularyStoreError: Error, Equatable {
    /// Не удалось создать или найти базовый каталог (например, Application Support недоступен).
    /// Единственная ошибка, которую хранилище бросает наружу: без базового каталога у словаря
    /// вообще нет места на диске, и делать вид, что «словарь просто пуст», нельзя — следующая
    /// же запись потеряется молча.
    case baseDirectoryUnavailable

    /// Файл словаря существует, но не читается или не разбирается как JSON-массив.
    ///
    /// Именно ошибка, а не пустой словарь. Разница не академическая: при молчаливой пустоте
    /// человек видит «словарь пуст», добавляет одно слово — и `replaceAll` затирает
    /// повреждённый файл, вместе с которым исчезает всё, что ещё можно было спасти вручную.
    /// Бросок оставляет вызывающей стороне выбор: показать «не смогли прочитать словарь»
    /// и не перезаписывать файл. Фейл-софт там, где он нужен по R28/AC20 (сборка окружения
    /// и конвейер диктовки), делается через `try?` на стороне вызова — и делается осознанно.
    case fileCorrupted
}

/// Хранилище пользовательского словаря на диске:
/// `~/Library/Application Support/app.kekoso.Kekoso/vocabulary.json` (R26).
///
/// Формат — единый JSON-массив, а не JSON Lines `TranscriptHistory`. Причина в том, какая
/// операция здесь основная: словарь **переписывается целиком** (добавление, правка, удаление,
/// импорт), тогда как история только пополняется. Append-only-формат, который спасает историю
/// от потери последней реплики, для словаря не даёт ничего, а читается хуже человеком, который
/// однажды захочет открыть свой словарь текстовым редактором.
///
/// Но у единого массива есть своя цена, и её приходится платить явно: штатный
/// `JSONDecoder().decode([VocabularyEntry].self, …)` работает по принципу «всё или ничего» —
/// один элемент с неверным типом поля обнулил бы весь словарь. `TranscriptHistory` защищён от
/// этого построчным чтением (`TranscriptHistory.swift:189-194`); здесь ту же устойчивость (R29)
/// даёт обёртка `FailableEntry`, которая глотает ошибку **отдельного элемента** и превращает
/// его в `nil`, не роняя разбор остальных.
///
/// Два отсутствия различаются намеренно и по-разному видны наружу:
/// - **файла нет** — законный пустой словарь, ни ошибки, ни записи в лог: так выглядит первый
///   запуск;
/// - **файл нечитаем целиком** — `VocabularyStoreError.fileCorrupted` плюс запись в лог.
///   Соблазн вернуть и здесь пустой словарь велик — R28 и AC20 требуют, чтобы повреждённый
///   файл не ронял ни запуск, ни диктовку. Но требование адресовано приложению, а не
///   хранилищу: фейл-софт делает вызывающая сторона через `try?` (так собирается
///   `AppEnvironment`), и делает осознанно. Хранилище, солгавшее «словарь пуст», отнимает
///   у экрана возможность сказать правду — а следующая же правка словаря вызовет
///   `replaceAll` и уничтожит повреждённый файл вместе с остатками данных. Это ровно тот
///   случай, когда один `nil` на два разных состояния стоит пользователю его данных.
/// `@unchecked Sendable` — осознанная, а не механическая пометка. `VocabularyStoring`
/// объявлен `Sendable` (хранилище держит `AppEnvironment`, а читает экран словаря), но
/// `FileManager` компилятор `Sendable` не считает, и без пометки тип даёт предупреждение
/// «this is an error in the Swift 6 language mode». Безопасность здесь фактическая:
/// в продакшене хранится `FileManager.default`, чьи методы документированы как
/// потокобезопасные, а подменённый экземпляр существует только в тестах и используется
/// из одного потока. Соседний `TranscriptHistory` предупреждения не даёт просто потому,
/// что его протокол `TranscriptStoring` вообще не `Sendable`.
nonisolated struct VocabularyStore: VocabularyStoring, @unchecked Sendable {
    private let fileManager: FileManager
    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "vocabulary")

    /// URL файла словаря. В продакшене — путь по умолчанию, в тестах — временный файл.
    let fileURL: URL

    /// Физическое подтверждение записи. Отдельным свойством — единственно ради теста: обещание
    /// «отказ `fsync` не выдаётся за отказ записи» иначе не проверить, потому что уронить
    /// `fsync` поверх успешного `rename` файловая система тесту не даёт.
    private let synchronize: @Sendable (URL) throws -> Void

    /// Создаёт хранилище с путём по умолчанию:
    /// `~/Library/Application Support/app.kekoso.Kekoso/vocabulary.json`.
    ///
    /// - Throws: `VocabularyStoreError.baseDirectoryUnavailable`, если системный каталог
    ///   Application Support недоступен.
    init(fileManager: FileManager = .default) throws {
        guard let appSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            throw VocabularyStoreError.baseDirectoryUnavailable
        }

        let bundleID = Bundle.main.bundleIdentifier ?? "app.kekoso.Kekoso"
        self.fileManager = fileManager
        self.synchronize = Self.flushToDisk
        self.fileURL = appSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("vocabulary.json", isDirectory: false)
    }

    /// Создаёт хранилище с явно заданным путём к файлу (для тестов на временном каталоге).
    init(
        fileURL: URL,
        fileManager: FileManager = .default,
        synchronize: @escaping @Sendable (URL) throws -> Void = VocabularyStore.flushToDisk
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.synchronize = synchronize
    }

    /// Сбрасывает файл на диск. Ошибку бросает, а не гасит: решение, что с ней делать,
    /// принимает `replaceAll` — и принимает его в одном месте, а не по разу на каждый вызов.
    static func flushToDisk(_ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    /// Читает словарь с диска.
    ///
    /// Три исхода, и они намеренно различимы снаружи:
    /// - файла нет или он пуст — `VocabularyLoad.empty`, законный первый запуск;
    /// - файл не читается или не разбирается целиком — бросок `fileCorrupted`;
    /// - файл разобран, но часть элементов не стала записями (R29) — записи возвращаются, а
    ///   число потерянных едет наружу в `skippedCount`.
    ///
    /// Третий исход раньше был неотличим от первых двух: остальные записи возвращались, а о
    /// пропуске знал только `logger`. Наружу не уходило ничего, поэтому экран показывал на
    /// запись меньше молча, а первая же правка любого другого слова вызывала `replaceAll` с
    /// урезанным массивом — и запись, которую ещё можно было вытащить текстовым редактором,
    /// исчезала навсегда. Лог здесь остаётся (он нужен при разборе жалобы), но он больше не
    /// единственный, кто знает о потере.
    func load() throws -> VocabularyLoad {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return .empty
        }

        guard let data = try? Data(contentsOf: fileURL) else {
            logger.error("Файл словаря существует, но не читается")
            throw VocabularyStoreError.fileCorrupted
        }
        guard !data.isEmpty else {
            return .empty
        }

        guard let wrapped = try? Self.decoder().decode([FailableEntry].self, from: data) else {
            // Файл не разбирается как JSON-массив целиком — это повреждение, а не «записей
            // пока нет». Отдать здесь пустой словарь значило бы разрешить `replaceAll`
            // затереть то, что ещё можно спасти.
            logger.error("Файл словаря повреждён и не разобран целиком")
            throw VocabularyStoreError.fileCorrupted
        }

        let entries = wrapped.compactMap(\.value)
        let skippedCount = wrapped.count - entries.count
        if skippedCount > 0 {
            logger.error("Пропущено записей словаря при чтении: \(skippedCount, privacy: .public)")
        }
        return VocabularyLoad(entries: entries, skippedCount: skippedCount)
    }

    /// Переписывает словарь целиком.
    ///
    /// Запись атомарная (`Data.write(options: .atomic)` — новый файл и `rename` поверх старого),
    /// поэтому прерывание процесса посреди операции оставляет на диске либо прежний словарь,
    /// либо новый, но не половину: диктовка может читать файл параллельно и обязана видеть
    /// цельный снимок.
    ///
    /// `fsync` — **best-effort**, его отказ уходит в лог, а не наружу. Две причины, и обе
    /// касаются пользователя напрямую:
    /// - `synchronize()` зовётся уже **после** успешного `rename`, то есть на диске к этому
    ///   моменту лежит новый словарь. Выброси эту ошибку наружу — экран скажет «Your words on
    ///   disk are unchanged», и это будет неправдой ровно в тот момент, когда человеку важнее
    ///   всего знать правду о своих данных;
    /// - целостность даёт сам `rename`, а не `fsync`: пережить нужно падение приложения, а не
    ///   пропажу питания посреди сохранения слова.
    ///
    /// Чем этот случай отличается от `TranscriptHistory.append`, где `fsync` обязателен и
    /// бросает: там история — единственная страховка на случай неудачной вставки, и она обязана
    /// лечь на диск **до** того, как текст поедет в чужое поле; «сохранено» там означает
    /// «переживёт то, что случится через миллисекунду». Здесь же человек сам только что набрал
    /// слово и видит его в списке, а операция стоит на главном потоке между его ⏎ и откликом
    /// интерфейса — платить за каждый клик физическим подтверждением записи (единицы-десятки
    /// миллисекунд на реальном диске, и это блокировка UI) не за что.
    ///
    /// Поэтому `fsync` уходит **с вызывающего потока** в фоновую задачу, а не просто перестаёт
    /// бросать. Разница существенная: не бросающий, но по-прежнему ожидаемый `fsync` блокировал
    /// бы интерфейс ровно так же, просто молча — на каждое ⏎, каждое «Save», каждое «Delete».
    /// Ждать его нечему: результат никому не нужен, а на диске к моменту старта задачи уже
    /// лежит новый словарь.
    ///
    /// Сама запись остаётся синхронной намеренно: кодирование пары килобайт и `rename` — это
    /// микросекунды, а взамен вызывающий код получает результат сразу и не показывает список,
    /// которого на диске нет. Увод записи в фон потребовал бы от экрана жить в состоянии
    /// «сохраняем», где человек продолжает печатать поверх ещё не подтверждённого словаря, —
    /// цена куда выше выигрыша.
    func replaceAll(_ entries: [VocabularyEntry]) throws {
        try ensureDirectoryExists()

        let data = try Self.encoder().encode(entries)
        try data.write(to: fileURL, options: .atomic)

        let flush = synchronize
        let url = fileURL
        let log = logger
        Task.detached(priority: .utility) {
            do {
                try flush(url)
            } catch {
                log.error(
                    "Не удалось сбросить словарь на диск (fsync): \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    /// Создаёт каталог словаря, если его ещё нет. Сам файл заранее не создаётся: его создаёт
    /// атомарная запись, а пустой файл-заглушка только сделал бы «словаря ещё нет»
    /// неотличимым от «словарь пуст».
    private func ensureDirectoryExists() throws {
        let directory = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    /// Обёртка, гасящая ошибку разбора одного элемента массива.
    ///
    /// Ключевое здесь — что `init(from:)` **не бросает**: неудачный элемент становится `nil`,
    /// а `JSONDecoder` спокойно переходит к следующему. Без этого один элемент с неверным
    /// типом поля стоил бы пользователю всего словаря (R29).
    private struct FailableEntry: Decodable {
        let value: VocabularyEntry?

        init(from decoder: Decoder) throws {
            value = try? VocabularyEntry(from: decoder)
        }
    }

    /// Даты — секундами с 1970, как в `TranscriptHistory`: формат хранения дат в проекте один,
    /// иначе файлы, записанные разными хранилищами, начали бы расходиться на ровном месте.
    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
