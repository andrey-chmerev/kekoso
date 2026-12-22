//
//  FileTranscriptStore.swift
//  Kekoso
//

import Foundation

/// Ошибки хранилища расшифровок файлов.
nonisolated enum FileTranscriptStoreError: Error, Equatable {
    /// Не удалось создать или найти базовый каталог (например, Application Support недоступен).
    case baseDirectoryUnavailable

    /// Файл целиком не декодируется как UTF-8 — это реальное повреждение, а не «записей пока
    /// нет», и его нельзя тихо подменять пустым списком: тогда пользователь решил бы, что
    /// расшифровок файлов не было, хотя на диске лежат нечитаемые байты. Отдельная битая
    /// СТРОКА внутри иначе валидного файла — не эта ошибка, она пропускается построчно
    /// в `readAll` (см. документацию метода).
    case corruptedFile
}

/// Источник расшифровки: локальный файл на диске или ссылка (например, YouTube).
nonisolated enum FileTranscriptSource: Codable, Equatable {
    /// Путь к файлу на диске на момент расшифровки — строкой, а не `URL`: security-scoped
    /// bookmark'и для повторного доступа к файлу вне песочницы — отдельная задача, не эта.
    case file(path: String)

    /// Ссылка, из которой была скачана аудиодорожка.
    case link(url: String)
}

/// Один сегмент расшифровки файла с таймкодами.
///
/// Отдельный тип от `Segment` в `ASR/ASREngine.swift` — намеренно: тот файл одновременно
/// меняет параллельная фича `models-library` (тот же довод, что и в doc-комментарии
/// `FileTranscribing.swift` про разведение протоколов), и формат хранения на диске не должен
/// зависеть от типа, чья форма сейчас нестабильна.
nonisolated struct FileTranscriptSegment: Codable, Equatable {
    let text: String
    let startTime: TimeInterval
    let endTime: TimeInterval
    var speaker: Int?
    var speakerName: String?
}

/// Одна запись расшифровки файла или ссылки: что распознавалось и что получилось.
nonisolated struct FileTranscriptRecord: Codable, Equatable, Identifiable {
    let id: UUID
    let date: Date
    let source: FileTranscriptSource

    /// Длительность исходного медиа в секундах — в отличие от `TranscriptRecord.duration`
    /// (диктовка вживую), для файла она известна всегда: файл прочитан целиком до того, как
    /// запись вообще появляется, поэтому поле не опционально.
    let duration: TimeInterval

    /// Код языка расшифровки (например, "ru", "en") — намеренно строка, а не `ASRLanguage`
    /// из `ASR/ASREngine.swift`: тот тип принадлежит параллельной фиче `models-library`,
    /// которая сейчас меняет форму ASR-слоя (см. doc-комментарий `FileTranscriptSegment`).
    /// `nil` — язык не определён/не указан.
    let language: String?

    let text: String
    let segments: [FileTranscriptSegment]

    init(
        id: UUID = UUID(),
        date: Date = Date(),
        source: FileTranscriptSource,
        duration: TimeInterval,
        language: String? = nil,
        text: String,
        segments: [FileTranscriptSegment] = []
    ) {
        self.id = id
        self.date = date
        self.source = source
        self.duration = duration
        self.language = language
        self.text = text
        self.segments = segments
    }
}

/// Узкая поверхность хранения расшифровок файлов, видимая наружу. Конкретный формат на
/// диске (`FileTranscriptStore`) остаётся деталью реализации за этим протоколом.
nonisolated protocol FileTranscriptStoring: Sendable {
    /// Путь к файлу хранилища на диске — не только для диагностики: `MCPTranscriptionTools`
    /// использует директорию этого пути, чтобы положить рядом отдельный файл с полным текстом
    /// расшифровки, когда она длиннее `MCPOutputLimit.maxCharacters` (REV-19). Сам общий
    /// `file-transcripts.jsonl` для этого не годится — там вперемешку лежат все записи,
    /// и агенту пришлось бы разбирать JSON Lines и искать свою строку по id ради простого
    /// чтения хвоста; выделенный файл читается как есть.
    var fileURL: URL { get }

    /// Дописывает запись; см. `FileTranscriptStore.append` про гарантии сохранности.
    func append(_ record: FileTranscriptRecord) throws

    /// Читает все записи; см. `FileTranscriptStore.readAll` про устойчивость к повреждению.
    func readAll() throws -> [FileTranscriptRecord]
    func latest(for source: FileTranscriptSource) throws -> FileTranscriptRecord?
}

nonisolated extension FileTranscriptStoring {
    func latest(for source: FileTranscriptSource) throws -> FileTranscriptRecord? {
        try readAll().last { $0.source == source }
    }
}

/// Хранилище расшифровок файлов и ссылок на диске — отдельное от `TranscriptHistory` (R17).
///
/// `TranscriptHistory.readAll` читает весь `history.jsonl` в память при каждом открытии
/// раздела History (`Shell/HistoryView.swift:86`). Расшифровки файлов несут сегменты
/// с таймкодами и потенциально длинный текст — пакетный прогон на десятки файлов раздул бы
/// `history.jsonl` настолько, что открытие History заметно затормозило бы. Свой файл
/// `file-transcripts.jsonl` решает это структурно: этот тип вообще не читает и не пишет
/// `history.jsonl`, поэтому его размер и скорость открытия History от него не зависят.
///
/// Формат — тот же приём, что и у `TranscriptHistory`: JSON Lines, append-only, `fsync`
/// через `FileHandle.synchronize()` до возврата из `append`, устойчивость `readAll`
/// к повреждённой отдельной строке (аварийное завершение процесса портит максимум последнюю
/// недописанную строку, а не весь файл).
nonisolated struct FileTranscriptStore: FileTranscriptStoring, HistoryPruning {
    /// `nonisolated(unsafe)` — по той же причине, что и у `ModelStorage.fileManager`:
    /// `FileManager` не `Sendable`, но `.default` потокобезопасен, а делегат не выставляется.
    private nonisolated(unsafe) let fileManager: FileManager

    /// URL файла хранилища. В продакшене — путь по умолчанию, в тестах — временный файл.
    let fileURL: URL

    /// Создаёт хранилище с путём по умолчанию:
    /// `~/Library/Application Support/app.kekoso.Kekoso/file-transcripts.jsonl`.
    ///
    /// - Throws: `FileTranscriptStoreError.baseDirectoryUnavailable`, если системный каталог
    ///   Application Support недоступен.
    init(fileManager: FileManager = .default) throws {
        guard let appSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            throw FileTranscriptStoreError.baseDirectoryUnavailable
        }

        let bundleID = Bundle.main.bundleIdentifier ?? "app.kekoso.Kekoso"
        self.fileManager = fileManager
        self.fileURL = appSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("file-transcripts.jsonl", isDirectory: false)
    }

    /// Создаёт хранилище с явно заданным путём к файлу (для тестов на временном каталоге).
    init(fileURL: URL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    /// Дописывает запись в конец файла и возвращает управление только после того, как данные
    /// реально оказались на диске.
    ///
    /// Не переписывает существующее содержимое файла — только добавляет новую строку.
    func append(_ record: FileTranscriptRecord) throws {
        try ensureFileExists()
        let line = try Self.encodeLine(record)

        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
        try handle.synchronize()
    }

    /// Читает все записи хранилища с диска.
    ///
    /// Разводит «записей пока нет» и «файл повреждён»: отсутствующий файл — это первое, даёт
    /// пустой список без ошибки. Файл, целиком не декодируемый как UTF-8, — это второе, бросает
    /// `FileTranscriptStoreError.corruptedFile`. Отдельная неразбираемая строка внутри иначе
    /// валидного файла (например, недописанная из-за аварийного завершения на предыдущем
    /// `append`) к этой ошибке не приводит — она пропускается, остальные записи читаются.
    func readAll() throws -> [FileTranscriptRecord] {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return []
        }

        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else {
            return []
        }

        guard let text = String(bytes: data, encoding: .utf8) else {
            throw FileTranscriptStoreError.corruptedFile
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)

        return lines.compactMap { line -> FileTranscriptRecord? in
            guard let lineData = String(line).data(using: .utf8) else {
                return nil
            }
            return try? Self.decode(lineData)
        }
    }

    /// Удаляет записи старше отсечки (`HistoryPruning`) и возвращает, сколько удалила.
    ///
    /// Единственная операция этого хранилища, которая переписывает файл целиком: append-only
    /// путь `append` остаётся нетронутым, а уборка случается только по запуску приложения
    /// и по смене настройки срока. Нечего удалять — файл не трогается вовсе.
    ///
    /// Повреждённый файл (`readAll` бросает `corruptedFile`) уборка не «чинит» затиранием:
    /// ошибка уходит наверх, и нечитаемые байты остаются на диске. Молча переписать их пустым
    /// файлом значило бы под видом уборки по сроку уничтожить данные, которые, возможно, ещё
    /// можно достать руками.
    @discardableResult
    func removeRecords(olderThan cutoff: Date) throws -> Int {
        let records = try readAll()
        let surviving = records.filter { HistoryRetentionLogic.survives(date: $0.date, cutoff: cutoff) }
        let removed = records.count - surviving.count
        guard removed > 0 else { return 0 }
        try rewriteAll(surviving)
        return removed
    }

    /// Полностью переписывает файл — только для `removeRecords(olderThan:)`, см. её комментарий.
    private func rewriteAll(_ records: [FileTranscriptRecord]) throws {
        try ensureFileExists()

        var data = Data()
        for record in records {
            data.append(try Self.encodeLine(record))
        }
        try data.write(to: fileURL, options: .atomic)

        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    private func ensureFileExists() throws {
        let directory = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        if !fileManager.fileExists(atPath: fileURL.path) {
            fileManager.createFile(atPath: fileURL.path, contents: nil)
        }
    }

    /// Новые задания всегда в конце JSONL. Для остальных строк читаем только
    /// источник, не создавая сотни тысяч объектов с таймкодами.
    func latest(for source: FileTranscriptSource) throws -> FileTranscriptRecord? {
        guard fileManager.fileExists(atPath: fileURL.path) else { return nil }
        let bytes = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        var end = bytes.endIndex
        let newline = Data([10])
        let decoder = JSONDecoder()
        while end > 0 {
            let start = bytes.range(of: newline, options: .backwards, in: 0..<end)?.upperBound ?? 0
            let line = bytes[start..<end]
            if !line.isEmpty, (try? decoder.decode(SourceOnly.self, from: line))?.source == source,
               let record = try? Self.decode(line) { return record }
            if start == 0 { break }
            end = start - 1
        }
        return nil
    }

    private struct SourceOnly: Decodable { let source: FileTranscriptSource }

    private static func encodeLine(_ record: FileTranscriptRecord) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        var data = try encoder.encode(record)
        data.append(0x0A) // '\n' — разделитель записей в формате JSON Lines.
        return data
    }

    private static func decode(_ data: Data) throws -> FileTranscriptRecord {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(FileTranscriptRecord.self, from: data)
    }
}
