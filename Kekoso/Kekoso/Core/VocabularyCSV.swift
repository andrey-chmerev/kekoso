//
//  VocabularyCSV.swift
//  Kekoso
//

import Foundation

// MARK: - Результат разбора

/// `nonisolated` на расширении обязательно и не дублирует пометку самого `enum`: при
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` изоляция типа на расширение не
/// распространяется (см. `.planning/memory/conventions.md ## Изоляция акторов`).
nonisolated extension VocabularyLogic {
    /// Строка файла, которую удалось разобрать. Поля лежат здесь **ровно в том виде, в каком
    /// они были в файле**: нормализация (NFC, схлопывание пробелов) — забота слияния, которое
    /// видит обе стороны сравнения. RFC 4180 п.4 прямо запрещает трогать пробелы внутри поля,
    /// а для словаря замен обрезка необратима: восстановить съеденный пробел уже нечем.
    ///
    /// `line` — физический номер строки в файле, начиная с 1, вместе с заголовком. Он нужен
    /// не парсеру, а отчёту: «пропущена строка 3» человек может проверить в своём редакторе,
    /// «пропущена третья запись» — нет.
    nonisolated struct ParsedRow: Sendable, Equatable {
        let line: Int
        let word: String
        let replacement: String
    }

    /// Строка, которую разобрать не удалось. Одна испорченная строка не отменяет весь файл
    /// (R24, R29), но и молчать о ней нельзя — иначе часть словаря пропадёт незаметно.
    nonisolated struct SkippedRow: Sendable, Equatable {
        let line: Int
        /// Английская строка для показа человеку — почему строка не пошла в словарь (R25).
        let reason: String
    }

    /// Итог разбора файла. Два исхода, а не один список с флагом: «файл прочитан, часть строк
    /// пропущена» и «файл не годится целиком» требуют от интерфейса разного — в первом случае
    /// импорт продолжается с отчётом, во втором показывается предупреждение и импорта нет
    /// (R22, AC18). Схлопывать их в пустой результат нельзя: пустой словарь — законный исход
    /// (файл из одного заголовка), и путать его с отказом значит врать пользователю.
    nonisolated enum CSVParseResult: Sendable, Equatable {
        /// Файл прочитан. `rows` могут быть пустыми — это не ошибка.
        case parsed(rows: [ParsedRow], skipped: [SkippedRow])
        /// Файл не годится целиком; `reason` — готовая английская строка для показа.
        case rejected(reason: String)
    }

    /// Мягкий предел размера файла словаря.
    ///
    /// Словарь на тысячи записей весит десятки килобайт, а документированный предел массового
    /// импорта у Wispr Flow — 3 МБ. Четыре мегабайта оставляют запас на порядок и при этом
    /// отсекают то, ради чего предел и заведён: случайно перетащенный дамп базы или видео,
    /// на разбор которого уйдёт память и минуты (Edge Case «файл на 100 МБ или бинарный»).
    /// Первым рубежом предел проверяется **до чтения файла с диска** — по размеру из файловой
    /// системы (`VocabularyImportPanel`): иначе сотня мегабайт сначала целиком ляжет в память
    /// и пройдёт декодирование, то есть защита сработает уже после того, от чего защищает.
    /// Проверка здесь, по байтам, — второй рубеж, для тех, кто зовёт разбор напрямую.
    static var maxCSVByteCount: Int { 4 * 1024 * 1024 }

    /// Отказ по размеру — одной формулировкой на оба рубежа.
    ///
    /// Панель узнаёт размер файла раньше, чем его содержимое, и обязана отказать теми же
    /// словами, что и разбор: две формулировки одного отказа разъедутся при первой же правке
    /// предела, и человек получит разные ответы на один и тот же файл.
    ///
    /// - Parameter byteCount: размер файла в байтах.
    /// - Returns: готовая английская причина отказа; `nil` — файл в пределах.
    static func oversizeRejection(forByteCount byteCount: Int) -> String? {
        byteCount <= maxCSVByteCount ? nil : Rejection.tooLarge(limit: maxCSVByteCount)
    }

    // MARK: - Разбор

    /// Разбирает CSV пользовательского словаря (R18–R22, R24).
    ///
    /// Принимает `Data`, а не `String`, потому что определение кодировки — часть разбора:
    /// файл приходит из Excel и «Блокнота», где кодировка нигде не объявлена (Pitfall 3).
    ///
    /// - Parameter data: сырые байты файла.
    /// - Returns: `.parsed` — разобранные и пропущенные строки; `.rejected` — файл не годится
    ///   целиком, с причиной, пригодной для показа человеку.
    /// - Parameter acceptingUncertainEncoding: человек уже увидел предупреждение о неопознанной
    ///   кодировке и подтвердил импорт (AC18). Тогда файл читается «как получится» —
    ///   `TextEncodingDetector.decodeBestEffort`. По умолчанию `false`: без явного согласия
    ///   молчаливо импортировать возможно испорченный текст нельзя, это и есть суть R22.
    static func parseCSV(_ data: Data, acceptingUncertainEncoding: Bool = false) -> CSVParseResult {
        if let reason = oversizeRejection(forByteCount: data.count) {
            return .rejected(reason: reason)
        }

        return parseCSV(
            data,
            decodedAs: TextEncodingDetector.decode(data),
            acceptingUncertainEncoding: acceptingUncertainEncoding
        )
    }

    /// Разбор с **уже полученным** итогом определения кодировки.
    ///
    /// Панель спрашивает детектор сама — иначе неопознанная кодировка вернулась бы обычным
    /// `.rejected`, неотличимым от «файл бинарный», и задать вопрос «импортировать всё равно?»
    /// было бы не по чему (R22, AC18). Без этого входа детектор прогонялся бы по тем же байтам
    /// второй раз: проверка BOM, полная попытка UTF-8 со сканом шума, системное определение —
    /// всё дважды, и на файле в мегабайты это уже не мелочь.
    ///
    /// - Parameter data: сырые байты. Нужны и здесь: если человек согласился на файл с
    ///   неопознанной кодировкой, текст выжимается «как получится» именно из байтов.
    /// - Parameter outcome: итог `TextEncodingDetector.decode` **для этих же байтов**.
    /// - Parameter acceptingUncertainEncoding: см. `parseCSV(_:acceptingUncertainEncoding:)`.
    static func parseCSV(
        _ data: Data,
        decodedAs outcome: TextEncodingDetector.Outcome,
        acceptingUncertainEncoding: Bool = false
    ) -> CSVParseResult {
        if let reason = oversizeRejection(forByteCount: data.count) {
            return .rejected(reason: reason)
        }

        let text: String
        switch outcome {
        case let .decoded(decoded, _):
            text = decoded
        case let .uncertain(reason):
            // Причина проходит наружу дословно: детектор уже сформулировал её для человека,
            // и подменять её общим «файл не прочитан» значит потерять единственную подсказку,
            // что делать дальше (AC18).
            guard acceptingUncertainEncoding, let guess = TextEncodingDetector.decodeBestEffort(data) else {
                return .rejected(reason: reason)
            }
            // Согласие получено — но если байты не читаются вообще ничем, соглашаться не
            // на что, и отказ остаётся отказом.
            text = guess
        }

        // Отсев бинарного — по NUL в **декодированном тексте**, а не по NUL в байтах:
        // UTF-16LE — это ASCII вперемешку с нулями («word» = 77 00 6F 00 72 00 64 00,
        // проверено), и байтовая проверка отклоняла бы ровно тот экспорт «Unicode Text»
        // из Excel, который R22 обязывает принимать.
        guard !text.unicodeScalars.contains(nul) else {
            return .rejected(reason: Rejection.binary)
        }

        return classify(readRecords(from: text))
    }

    // MARK: - Конечный автомат

    /// Запись файла: набор полей плюс номер строки, на которой она началась. Запись и строка —
    /// не одно и то же: поле в кавычках может содержать переводы строк и растянуть одну запись
    /// на несколько физических строк (R19).
    private nonisolated struct RawRecord {
        let line: Int
        let fields: [String]
        /// Кавычка открылась и не закрылась до конца файла. Не падать, а сообщить.
        let isUnterminated: Bool
    }

    /// Разбирает текст на записи посимвольным автоматом **по `unicodeScalars`**.
    ///
    /// Обход по `Character` здесь был бы тихой катастрофой: `"\r\n"` — один grapheme cluster
    /// по UAX#29, поэтому ветки `case "\r"` и `case "\n"` на нём не сработают **никогда**,
    /// и любой файл из Excel склеится в одну запись (Pitfall 1, замерено на этой машине:
    /// `"\r\n".count == 1`). По той же причине не годится и `split(separator: "\n")`.
    private static func readRecords(from text: String) -> [RawRecord] {
        var scanner = RecordScanner(text: text)
        return scanner.scan()
    }

    /// Состояние автомата, вынесенное в отдельный тип: у разбора CSV семь переменных
    /// состояния сразу, и держать их локальными в одной функции — верный способ однажды
    /// забыть сбросить одну из них при добавлении ветки.
    private nonisolated struct RecordScanner {
        private let scalars: [Unicode.Scalar]
        private let delimiter: Unicode.Scalar

        private var records: [RawRecord] = []
        private var fields: [String] = []
        private var field = ""
        private var inQuotes = false
        /// Отличает «файл закончился после перевода строки» от «последняя запись не дописана»:
        /// без этого флага завершающий перевод строки порождал бы лишнюю пустую запись, а его
        /// отсутствие — теряло бы последнюю (R19).
        private var hasPendingRecord = false
        /// Физический номер текущей строки файла и номер строки, на которой началась запись.
        /// Разные величины: запись с полем в кавычках может занимать несколько строк.
        private var line = 1
        private var recordLine = 1
        private var index = 0

        init(text: String) {
            scalars = Array(text.unicodeScalars)
            delimiter = detectDelimiter(in: scalars)
        }

        mutating func scan() -> [RawRecord] {
            while index < scalars.count {
                if inQuotes {
                    stepInsideQuotes()
                } else {
                    stepOutsideQuotes()
                }
            }

            // Файл без завершающего перевода строки не теряет последнюю запись (R19).
            if hasPendingRecord || inQuotes {
                fields.append(field)
                records.append(RawRecord(line: recordLine, fields: fields, isUnterminated: inQuotes))
            }

            return records
        }

        private mutating func stepInsideQuotes() {
            let scalar = scalars[index]

            if scalar == quote {
                // Удвоенная кавычка внутри кавычек — это одна кавычка в данных (R19).
                if index + 1 < scalars.count, scalars[index + 1] == quote {
                    field.unicodeScalars.append(quote)
                    index += 2
                    return
                }
                inQuotes = false
                index += 1
                return
            }

            if let width = newlineWidth(in: scalars, at: index) {
                // Перевод строки внутри кавычек — часть поля. В данные он кладётся
                // единообразным `\n`: чем именно файл разделял строки — свойство файла,
                // а не словаря, и запись не должна зависеть от того, в каком редакторе
                // её сохранили. Физический счётчик строк при этом обязан двигаться,
                // иначе номера в отчёте поедут начиная с первого многострочного поля.
                field.unicodeScalars.append(lineFeed)
                line += 1
                index += width
                return
            }

            field.unicodeScalars.append(scalar)
            index += 1
        }

        private mutating func stepOutsideQuotes() {
            let scalar = scalars[index]

            if scalar == quote {
                inQuotes = true
                hasPendingRecord = true
                index += 1
                return
            }

            if scalar == delimiter {
                fields.append(field)
                field = ""
                hasPendingRecord = true
                index += 1
                return
            }

            if let width = newlineWidth(in: scalars, at: index) {
                finishRecord(newlineWidth: width)
                return
            }

            field.unicodeScalars.append(scalar)
            hasPendingRecord = true
            index += 1
        }

        private mutating func finishRecord(newlineWidth width: Int) {
            if hasPendingRecord {
                fields.append(field)
                records.append(RawRecord(line: recordLine, fields: fields, isUnterminated: false))
            }

            field = ""
            fields = []
            hasPendingRecord = false
            line += 1
            index += width
            // Пустая строка между записями просто двигает счётчик: это не ошибка формата,
            // и превращать её в пропущенную строку в отчёте незачем.
            recordLine = line
        }
    }

    /// Ширина перевода строки в скалярах: 2 для CRLF, 1 для одиночных CR и LF (R20).
    /// `nil` — на этой позиции не перевод строки.
    private static func newlineWidth(in scalars: [Unicode.Scalar], at index: Int) -> Int? {
        let scalar = scalars[index]

        if scalar == carriageReturn {
            if index + 1 < scalars.count, scalars[index + 1] == lineFeed {
                return 2
            }
            return 1
        }

        return scalar == lineFeed ? 1 : nil
    }

    /// Определяет разделитель по первой строке **вне кавычек** (R21).
    ///
    /// Именно вне кавычек: файл, где первое поле — `"a;b"`, разделяется запятой, и точка
    /// с запятой внутри кавычек не должна утянуть разбор за собой. Если ни одного кандидата
    /// на первой строке нет, берётся запятая: файл из одной колонки — законный список
    /// терминов, и отказывать ему не за что.
    private static func detectDelimiter(in scalars: [Unicode.Scalar]) -> Unicode.Scalar {
        var inQuotes = false
        var index = 0

        while index < scalars.count {
            let scalar = scalars[index]

            if scalar == quote {
                inQuotes.toggle()
                index += 1
                continue
            }

            if !inQuotes {
                if newlineWidth(in: scalars, at: index) != nil { break }
                if candidateDelimiters.contains(scalar) { return scalar }
            }

            index += 1
        }

        return comma
    }

    // MARK: - Отбор строк

    /// Раскладывает записи на годные и пропущенные. Одна испорченная строка не отменяет
    /// остальной файл (R24, AC17).
    ///
    /// Заголовок отбрасывается только тогда, когда за ним что-то есть. Файл из единственной
    /// строки `word,replacement` — это не шапка без данных, а законная пара «искомое →
    /// замена»: по R18 заголовок необязателен. Отбросив её, разбор вернул бы пустой результат,
    /// все счётчики оказались бы нулевыми, а отчёт сказал бы «Nothing to import» про непустой
    /// файл — ровно тот молчаливый отказ, которого здесь быть не должно. Поэтому правило: если
    /// после отброшенного заголовка не осталось ни разобранных строк, ни пропущенных, первая
    /// строка перечитывается как данные. Ни одна строка файла не исчезает без следа.
    private static func classify(_ records: [RawRecord]) -> CSVParseResult {
        guard let first = records.first, isHeader(first) else {
            return classified(records)
        }

        let body = classifyBody(records.dropFirst())
        guard body.rows.isEmpty, body.skipped.isEmpty else {
            return .parsed(rows: body.rows, skipped: body.skipped)
        }

        return classified(records)
    }

    /// Тот же разбор, но без гипотезы о заголовке: все записи — данные.
    private static func classified(_ records: [RawRecord]) -> CSVParseResult {
        let body = classifyBody(records)
        return .parsed(rows: body.rows, skipped: body.skipped)
    }

    /// Разбирает записи по одной, без единого решения о заголовке: то, что первая строка —
    /// шапка, решается снаружи, потому что зависит от судьбы всех остальных строк.
    private static func classifyBody(
        _ records: some Sequence<RawRecord>
    ) -> (rows: [ParsedRow], skipped: [SkippedRow]) {
        var rows: [ParsedRow] = []
        var skipped: [SkippedRow] = []

        for record in records {
            if record.isUnterminated {
                skipped.append(SkippedRow(line: record.line, reason: Rejection.unterminatedQuote))
                continue
            }

            guard record.fields.count <= 2 else {
                let reason = Rejection.unexpectedColumnCount(record.fields.count)
                skipped.append(SkippedRow(line: record.line, reason: reason))
                continue
            }

            guard let word = record.fields.first, !isBlank(word) else {
                skipped.append(SkippedRow(line: record.line, reason: Rejection.emptyWord))
                continue
            }

            // Пустая замена — это термин, а не брак: строка `OpenAI,` валидна (R18).
            let replacement: String = record.fields.count == 2 ? record.fields[1] : ""
            rows.append(ParsedRow(line: record.line, word: word, replacement: replacement))
        }

        return (rows, skipped)
    }

    /// Первая строка — заголовок `word,replacement`? Сравнение по обрезанному нижнему
    /// регистру: обрезка здесь безопасна, потому что относится к решению «это заголовок»,
    /// а не к данным — сами поля в `ParsedRow` уходят нетронутыми.
    private static func isHeader(_ record: RawRecord) -> Bool {
        guard let first = record.fields.first, headerCell(first) == "word" else { return false }
        guard record.fields.count > 1 else { return true }
        return headerCell(record.fields[1]) == "replacement"
    }

    private static func headerCell(_ field: String) -> String {
        field.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Поле пусто по существу — пустая строка или одни пробелы. Проверка, а не нормализация:
    /// содержимое поля остаётся нетронутым, решается только судьба строки.
    private static func isBlank(_ field: String) -> Bool {
        field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Символы

    private static var quote: Unicode.Scalar { "\"" }
    private static var comma: Unicode.Scalar { "," }
    private static var carriageReturn: Unicode.Scalar { "\r" }
    private static var lineFeed: Unicode.Scalar { "\n" }
    private static var nul: Unicode.Scalar { "\0" }

    /// Кандидаты в разделители (R21): запятая по RFC 4180, точка с запятой из Excel
    /// в локалях с десятичной запятой, табуляция из экспорта «Text (Tab delimited)».
    private static var candidateDelimiters: Set<Unicode.Scalar> { [",", ";", "\t"] }

    // MARK: - Причины отказа

    /// Строки для показа человеку (R25) — на языке интерфейса. Каждая называет, что именно
    /// не так, — без этого отчёт «пропущено 3» не даёт ни одной зацепки, что править в файле.
    private nonisolated enum Rejection {
        static var binary: String {
            Localized.text("""
                The file is not text: it contains binary data. \
                Export the vocabulary as CSV and import it again.
                """)
        }
        static var unterminatedQuote: String {
            Localized.text("The quoted field is never closed before the end of the file.")
        }
        static var emptyWord: String {
            Localized.text("The word column is empty.")
        }

        static func tooLarge(limit: Int) -> String {
            let megabytes = limit / (1024 * 1024)
            return Localized.text("""
                The file is too large for a vocabulary: the limit is \(megabytes) MB. \
                Import a smaller file.
                """)
        }

        static func unexpectedColumnCount(_ count: Int) -> String {
            Localized.text("Expected 2 columns (word, replacement), found \(count).")
        }
    }
}
