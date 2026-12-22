//
//  TranscriptHistory.swift
//  Kekoso
//

import Foundation

/// Ошибки хранилища истории расшифровок.
enum TranscriptHistoryError: Error, Equatable {
    /// Не удалось создать или найти базовый каталог (например, Application Support недоступен).
    case baseDirectoryUnavailable

    /// Запись с указанным `id` не найдена — обновить исход доставки для неё нельзя.
    case recordNotFound(UUID)
}

/// Исход доставки расшифрованного текста в активное поле ввода.
nonisolated enum TranscriptDeliveryOutcome: Codable, Equatable {
    /// Текст успешно вставлен в целевое приложение.
    case delivered

    /// Вставка не удалась — с причиной (например, "нет активного поля ввода",
    /// "нет разрешения Accessibility", "целевое приложение перехватило ⌘V").
    case notDelivered(reason: String)

    /// Исход ещё не известен — вставка ещё не была предпринята или её результат
    /// пока не сообщён обратно в историю.
    case pending
}

/// Трасса перевода в записи истории — что случилось при переводе, для показа рядом с текстом
/// и для отладки без сетевых логов (в лог не пишется текст пользователя, но запись истории —
/// на диске самого пользователя, поэтому здесь можно хранить больше, чем в `os.Logger`).
///
/// `Codable`: лежит вложенным полем в `TranscriptRecord`, который сам `Codable`.
nonisolated struct TranslationTrace: Codable, Equatable {
    /// Код языка-цели, на который переводили (или пытались перевести).
    let targetLanguage: String
    /// Фактическая модель из ответа OpenRouter. `nil` при сбое — модель могла не ответить
    /// вовсе (сеть, таймаут), и фактическую модель тогда узнать неоткуда.
    let modelID: String?
    /// `usage.cost` из ответа, в кредитах. `nil` при сбое или если поле не пришло в ответе.
    let cost: Double?
    /// Человекочитаемая причина неудачи (`TranslationLogic.failureMessage`). `nil` означает,
    /// что перевод удался — так же, как `TranscriptDeliveryOutcome.notDelivered(reason:)`
    /// хранит причину только для неуспеха, а не дублирует статус отдельным булем.
    ///
    /// Инвариант: `failureReason == nil ⇒ modelID != nil` — успешный перевод всегда знает
    /// фактическую модель из ответа, отказ — никогда (модель могла не ответить вовсе: сеть,
    /// таймаут). Обеспечивается в единственном месте, где рождается `TranslationTrace` —
    /// `TranslationResponseLogic.deliveryPlan` (в ветке `.success` оба поля заданы, в
    /// `.failure` — оба `nil`). Потребители полагаются на связку без повторной проверки:
    /// `HistoryLogic.translationLabel` и `MCPHistoryPayload.translationMark` читают
    /// `failureReason == nil` как «значит, и `modelID` есть» в одном `guard`.
    let failureReason: String?
}

/// Одна запись истории: продиктованный текст и то, что с ним случилось при доставке.
nonisolated struct TranscriptRecord: Codable, Equatable, Identifiable {
    let id: UUID
    let date: Date
    let text: String
    var outcome: TranscriptDeliveryOutcome
    var targetApplication: String?

    /// Длительность реплики в секундах — сколько человек говорил. Нужна ровно для одного:
    /// скорость речи (WPM) на главной считается как «слова ÷ минуты», и без длительности
    /// её посчитать нельзя.
    ///
    /// Опциональна намеренно: записи, сделанные до появления этого поля, лежат на диске без
    /// него, и они обязаны читаться дальше. `nil` означает «неизвестно» — такие записи
    /// участвуют в подсчёте слов и запусков, но не в средней скорости.
    var duration: TimeInterval?

    /// Исходная диктовка для сравнения после успешной правки или перевода.
    var originalText: String?

    /// Сведения о переводе только при диктовке через сочетание перевода.
    var translation: TranslationTrace?

    /// Отсутствует у старых записей, переводов и обычной диктовки без профиля.
    var rewrite: RewriteTrace?

    init(
        id: UUID = UUID(),
        date: Date = Date(),
        text: String,
        outcome: TranscriptDeliveryOutcome = .pending,
        targetApplication: String? = nil,
        duration: TimeInterval? = nil,
        originalText: String? = nil,
        translation: TranslationTrace? = nil,
        rewrite: RewriteTrace? = nil
    ) {
        self.id = id
        self.date = date
        self.text = text
        self.outcome = outcome
        self.targetApplication = targetApplication
        self.duration = duration
        self.originalText = originalText
        self.translation = translation
        self.rewrite = rewrite
    }
}

/// Хранилище истории расшифровок на диске — единственная страховка от потери
/// продиктованного текста, если вставка в активное поле не удалась.
///
/// Формат — JSON Lines (по одной JSON-записи на строку, append-only): `append` только
/// дописывает файл, никогда не переписывает его целиком. Это значит, что аварийное
/// завершение процесса может повредить максимум последнюю (недописанную) строку, а не
/// весь файл — и чтение (`readAll`) устойчиво к этому: повреждённая строка пропускается,
/// остальные записи читаются нормально.
///
/// `append` синхронный и завершён (включая `fsync` через `FileHandle.synchronize()`) до
/// того, как вызывающий код начнёт вставку текста в активное поле — порядок обязан быть
/// "история → вставка", а не наоборот, иначе при падении на вставке слова пользователя
/// исчезают насовсем.
///
/// Хранится вне каталога моделей (`Models.noindex`) — в отдельном файле
/// `~/Library/Application Support/app.kekoso.Kekoso/history.jsonl`.
nonisolated struct TranscriptHistory: HistoryPruning {
    /// `nonisolated(unsafe)` — по той же причине, что и у `FileTranscriptStore.fileManager`:
    /// `FileManager` не `Sendable`, но `.default` потокобезопасен, а делегат не выставляется.
    /// Нужно, чтобы хранилище можно было отдать фоновой уборке (`HistoryPruning: Sendable`).
    private nonisolated(unsafe) let fileManager: FileManager

    /// URL файла истории. В продакшене — путь по умолчанию, в тестах — временный файл.
    let fileURL: URL

    /// Создаёт хранилище с путём по умолчанию:
    /// `~/Library/Application Support/app.kekoso.Kekoso/history.jsonl`.
    ///
    /// - Throws: `TranscriptHistoryError.baseDirectoryUnavailable`, если системный каталог
    ///   Application Support недоступен.
    init(fileManager: FileManager = .default) throws {
        guard let appSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            throw TranscriptHistoryError.baseDirectoryUnavailable
        }

        let bundleID = Bundle.main.bundleIdentifier ?? "app.kekoso.Kekoso"
        self.fileManager = fileManager
        self.fileURL = appSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("history.jsonl", isDirectory: false)
    }

    /// Создаёт хранилище с явно заданным путём к файлу (для тестов на временном каталоге).
    init(fileURL: URL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    /// Дописывает запись в конец файла истории и возвращает управление только после того,
    /// как данные реально оказались на диске.
    ///
    /// Не переписывает существующее содержимое файла — только добавляет новую строку.
    /// Вызывающий код обязан дождаться завершения этого вызова до того, как начинать
    /// вставку текста в активное поле (см. документацию типа).
    func append(_ record: TranscriptRecord) throws {
        try ensureFileExists()
        let line = try Self.encodeLine(record)

        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
        try handle.synchronize()
    }

    /// Удаляет запись по `id`.
    ///
    /// Как и `updateOutcome`, переписывает файл целиком — это редкая операция по явному
    /// действию пользователя, отдельная от append-only пути записи, чью сохранность
    /// гарантирует именно `append`. Удаление отсутствующей записи ошибкой не является:
    /// пользователь нажал «удалить», записи нет — цель достигнута.
    func remove(id: UUID) throws {
        let records = try readAll()
        guard records.contains(where: { $0.id == id }) else { return }
        try rewriteAll(records.filter { $0.id != id })
    }

    /// Удаляет записи старше отсечки (`HistoryPruning`) и возвращает, сколько удалила.
    ///
    /// Файл переписывается целиком — как и `remove(id:)`/`updateOutcome`, это редкая операция
    /// (запуск приложения и смена настройки срока), отдельная от append-only пути записи.
    /// Если удалять нечего, файл не трогается вовсе: переписывать его ради нуля изменений
    /// значило бы на каждом запуске подставлять целую историю под обрыв записи.
    @discardableResult
    func removeRecords(olderThan cutoff: Date) throws -> Int {
        let records = try readAll()
        let surviving = records.filter { HistoryRetentionLogic.survives(date: $0.date, cutoff: cutoff) }
        let removed = records.count - surviving.count
        guard removed > 0 else { return 0 }
        try rewriteAll(surviving)
        return removed
    }

    /// Обновляет исход доставки (и опционально целевое приложение) для записи по `id`.
    ///
    /// - Throws: `TranscriptHistoryError.recordNotFound`, если запись с таким `id` не найдена.
    func updateOutcome(
        id: UUID,
        outcome: TranscriptDeliveryOutcome,
        targetApplication: String? = nil
    ) throws {
        var records = try readAll()
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw TranscriptHistoryError.recordNotFound(id)
        }

        records[index].outcome = outcome
        if let targetApplication {
            records[index].targetApplication = targetApplication
        }

        try rewriteAll(records)
    }

    /// Читает все записи истории с диска.
    ///
    /// Устойчиво к повреждению отдельных строк: строка, которая не разбирается как валидная
    /// запись (например, недописанная из-за аварийного завершения на предыдущем `append`),
    /// пропускается, а не роняет чтение остальных записей файла.
    func readAll() throws -> [TranscriptRecord] {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return []
        }

        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else {
            return []
        }

        guard let text = String(bytes: data, encoding: .utf8) else {
            // Файл целиком не декодируется как UTF-8 — считаем его повреждённым,
            // но не роняем чтение: истории просто пока нет.
            return []
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)

        return lines.compactMap { line -> TranscriptRecord? in
            guard let lineData = String(line).data(using: .utf8) else {
                return nil
            }
            return try? Self.decode(lineData)
        }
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

    /// Полностью переписывает файл истории. Используется редкими явными операциями
    /// (`remove(id:)`, `updateOutcome`, `removeRecords(olderThan:)`), отдельными от основного
    /// (append-only) пути записи, чью сохранность гарантирует именно `append`.
    private func rewriteAll(_ records: [TranscriptRecord]) throws {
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

    private static func encodeLine(_ record: TranscriptRecord) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        var data = try encoder.encode(record)
        data.append(0x0A) // '\n' — разделитель записей в формате JSON Lines.
        return data
    }

    private static func decode(_ data: Data) throws -> TranscriptRecord {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(TranscriptRecord.self, from: data)
    }
}
