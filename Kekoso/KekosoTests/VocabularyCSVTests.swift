//
//  VocabularyCSVTests.swift
//  KekosoTests
//

import Foundation
import TabularData
import Testing
@testable import Kekoso

/// Тесты разбора CSV пользовательского словаря (R18–R22, R24).
///
/// Файл приходит из чужого мира — Excel, «Блокнота», выгрузки из старой базы, — и всё, что
/// парсер поймёт неправильно, попадёт в словарь молча: пользователь увидит последствия
/// месяцы спустя, когда диктовка начнёт подставлять мусор. Поэтому здесь проверяется не
/// «разобралось», а «разобралось ровно так»: с номерами строк, с сохранёнными пробелами
/// и с явным перечнем того, что было отвергнуто и почему.
@Suite("Разбор CSV словаря (VocabularyLogic.parseCSV)")
struct VocabularyCSVTests {
    private typealias ParsedRow = VocabularyLogic.ParsedRow
    private typealias SkippedRow = VocabularyLogic.SkippedRow

    // MARK: - Помощники

    /// Принятый файл: разобранные строки и пропущенные. Отдельный тип нужен, чтобы
    /// `.rejected` в тестах формата валил тест сразу и с внятным сообщением, а не
    /// притворялся пустым результатом.
    private struct Parsed {
        let rows: [ParsedRow]
        let skipped: [SkippedRow]

        init?(_ result: VocabularyLogic.CSVParseResult) {
            guard case let .parsed(rows, skipped) = result else { return nil }
            self.rows = rows
            self.skipped = skipped
        }
    }

    private func parse(_ data: Data) throws -> Parsed {
        try #require(Parsed(VocabularyLogic.parseCSV(data)), "файл отклонён целиком")
    }

    private func parse(_ text: String) throws -> Parsed {
        try parse(Data(text.utf8))
    }

    /// Причина отказа от файла целиком; `nil` — файл был принят.
    private func rejection(_ data: Data) -> String? {
        guard case let .rejected(reason) = VocabularyLogic.parseCSV(data) else { return nil }
        return reason
    }

    // MARK: - Базовый разбор (AC14, R18)

    @Test("файл из десяти строк с заголовком даёт десять записей (AC14)")
    func tenRowsWithHeaderGiveTenEntries() throws {
        var lines: [String] = ["word,replacement"]
        for index in 1...10 {
            lines.append("word\(index),replacement\(index)")
        }
        let text: String = lines.joined(separator: "\n") + "\n"

        let parsed = try parse(text)

        #expect(parsed.rows.count == 10)
        #expect(parsed.skipped.isEmpty)
        // Номер строки — физический номер в файле, заголовок его занимает.
        #expect(parsed.rows.first == ParsedRow(line: 2, word: "word1", replacement: "replacement1"))
        #expect(parsed.rows.last == ParsedRow(line: 11, word: "word10", replacement: "replacement10"))
    }

    @Test("заголовок необязателен: первая строка без него читается как данные (R18)")
    func headerIsOptional() throws {
        let parsed = try parse("кот,пёс\nсобака,волк\n")

        #expect(parsed.rows.count == 2)
        #expect(parsed.rows.first == ParsedRow(line: 1, word: "кот", replacement: "пёс"))
    }

    @Test("заголовок опознаётся независимо от регистра и обрамляющих пробелов")
    func headerIsRecognizedRegardlessOfCaseAndSpaces() throws {
        let parsed = try parse(" Word , Replacement \nкот,пёс\n")

        #expect(parsed.rows == [ParsedRow(line: 2, word: "кот", replacement: "пёс")])
    }

    /// Заголовок по R18 необязателен, поэтому единственная строка `word,replacement` — это
    /// законная пара «искомое → замена», а не шапка без данных. Съев её как заголовок, разбор
    /// вернул бы пустой результат: все счётчики нулевые, отчёт говорит «Nothing to import»
    /// про непустой файл — молчаливый отказ, худший из возможных исходов импорта.
    @Test("файл из одной строки `word,replacement` читается как данные, а не исчезает")
    func singleHeaderLikeLineIsReadAsData() throws {
        let parsed = try parse("word,replacement\n")

        #expect(parsed.rows == [ParsedRow(line: 1, word: "word", replacement: "replacement")])
        #expect(parsed.skipped.isEmpty)
    }

    /// Обратная сторона того же правила: как только за первой строкой есть хоть какой-то след
    /// — пусть даже одна пропущенная строка, — она снова заголовок и данными не считается.
    @Test("заголовок остаётся заголовком, если за ним идёт хотя бы пропущенная строка")
    func headerStaysHeaderWhenOnlySkippedRowsFollow() throws {
        let parsed = try parse("word,replacement\n,orphan\n")

        #expect(parsed.rows.isEmpty)
        #expect(parsed.skipped.map(\.line) == [2])
    }

    @Test("ни одна строка непустого файла не исчезает без следа")
    func noLineOfANonEmptyFileDisappears() throws {
        // Каждый корпус — файл, целиком похожий на заголовок: один и в одну строку.
        for corpus in ["word,replacement", "word", " Word , Replacement \r\n", "word;replacement"] {
            let parsed = try parse(corpus)

            #expect(
                !parsed.rows.isEmpty || !parsed.skipped.isEmpty,
                "корпус \(corpus.debugDescription) исчез без следа"
            )
        }
    }

    @Test("пустой файл — это пустой словарь, а не отказ")
    func emptyFileIsEmptyVocabulary() throws {
        let parsed = try parse(Data())

        #expect(parsed.rows.isEmpty)
        #expect(parsed.skipped.isEmpty)
    }

    @Test("пустые строки между записями пропускаются молча, а не как ошибка")
    func blankLinesAreIgnoredSilently() throws {
        let parsed = try parse("word,replacement\n\nalpha,a\n\n")

        #expect(parsed.rows == [ParsedRow(line: 3, word: "alpha", replacement: "a")])
        #expect(parsed.skipped.isEmpty)
    }

    // MARK: - Переводы строк (R20, AC16, Pitfall 1)

    @Test("переводы строк LF, CR и CRLF разбивают файл одинаково (R20)")
    func allLineTerminatorsSplitRecords() throws {
        for terminator in ["\n", "\r", "\r\n"] {
            let parsed = try parse("alpha,a\(terminator)beta,b\(terminator)")

            #expect(parsed.rows.count == 2, "перевод строки \(terminator.debugDescription)")
            #expect(parsed.rows.map(\.word) == ["alpha", "beta"], "перевод строки \(terminator.debugDescription)")
            #expect(parsed.rows.map(\.line) == [1, 2], "перевод строки \(terminator.debugDescription)")
        }
    }

    /// Тест обязан падать, если обход перевести с `unicodeScalars` на `Character`:
    /// `"\r\n"` — один grapheme cluster, ветки `case "\r"` / `case "\n"` на нём не сработают
    /// никогда, и весь файл Excel склеится в одну запись (Pitfall 1, замерено).
    @Test("Windows-1251 с разделителем `;` и CRLF читается без искажений (AC16)")
    func windows1251WithSemicolonAndCRLF() throws {
        let text = "word;replacement\r\nкекосо;Kekoso\r\nпривет;здравствуйте\r\n"
        let data = try #require(text.data(using: .windowsCP1251))

        let parsed = try parse(data)

        #expect(parsed.rows.count == 2)
        #expect(parsed.rows[0] == ParsedRow(line: 2, word: "кекосо", replacement: "Kekoso"))
        #expect(parsed.rows[1] == ParsedRow(line: 3, word: "привет", replacement: "здравствуйте"))
    }

    @Test("файл без завершающего перевода строки не теряет последнюю запись (R19)")
    func lastRecordSurvivesMissingTrailingNewline() throws {
        let parsed = try parse("word,replacement\nalpha,a\nomega,z")

        #expect(parsed.rows.count == 2)
        #expect(parsed.rows.last == ParsedRow(line: 3, word: "omega", replacement: "z"))
    }

    // MARK: - Кавычки (R19)

    @Test("поля в кавычках: запятая, перевод строки и экранирование `\"\"` (R19)")
    func quotedFieldsFollowRFC4180() throws {
        // Корпус собирается из массива, а не многострочным литералом: поле
        // `"he said ""hi"""` содержит три кавычки подряд и закрыло бы литерал.
        let lines: [String] = [
            "word,replacement",
            "\"hello, world\",greeting",
            "\"line one",
            "line two\",multi",
            "\"he said \"\"hi\"\"\",quote"
        ]
        let text: String = lines.joined(separator: "\n") + "\n"

        let parsed = try parse(text)

        #expect(parsed.skipped.isEmpty)
        #expect(parsed.rows.count == 3)
        #expect(parsed.rows[0] == ParsedRow(line: 2, word: "hello, world", replacement: "greeting"))
        #expect(parsed.rows[1] == ParsedRow(line: 3, word: "line one\nline two", replacement: "multi"))
        // Строка 5, а не 4: перевод строки внутри кавычек — часть поля, но физический
        // счётчик строк он всё равно двигает, иначе номера в отчёте начнут врать.
        #expect(parsed.rows[2] == ParsedRow(line: 5, word: "he said \"hi\"", replacement: "quote"))
    }

    @Test("незакрытая кавычка в конце файла даёт пропущенную строку, а не падение")
    func unterminatedQuoteIsReportedNotFatal() throws {
        let parsed = try parse("word,replacement\nalpha,a\n\"broken,b\n")

        #expect(parsed.rows == [ParsedRow(line: 2, word: "alpha", replacement: "a")])
        #expect(parsed.skipped.count == 1)
        #expect(parsed.skipped.first?.line == 3)
        let reason = try #require(parsed.skipped.first?.reason)
        #expect(reason.localizedCaseInsensitiveContains("quote"))
    }

    // MARK: - Разделители (R21)

    @Test("разделитель-табуляция определяется автоматически (R21)")
    func tabDelimiterIsDetected() throws {
        let parsed = try parse("word\treplacement\nкекосо\tKekoso\n")

        #expect(parsed.rows == [ParsedRow(line: 2, word: "кекосо", replacement: "Kekoso")])
    }

    @Test("разделитель ищется только вне кавычек (R21)")
    func delimiterIsDetectedOutsideQuotesOnly() throws {
        // Точка с запятой стоит раньше запятой, но внутри кавычек — разделителем
        // обязана стать запятая, иначе первое же поле развалится надвое.
        let parsed = try parse("\"a;b\",c\nx,y\n")

        #expect(parsed.rows.count == 2)
        #expect(parsed.rows[0] == ParsedRow(line: 1, word: "a;b", replacement: "c"))
    }

    @Test("файл из одной колонки читается как список терминов")
    func singleColumnFileIsListOfTerms() throws {
        let parsed = try parse("OpenAI\nSuperwhisper\n")

        #expect(parsed.skipped.isEmpty)
        #expect(parsed.rows.map(\.word) == ["OpenAI", "Superwhisper"])
        #expect(parsed.rows.allSatisfy { $0.replacement.isEmpty })
    }

    // MARK: - Содержимое полей (R18, Pitfall 13)

    @Test("строка `OpenAI,` даёт валидный термин с пустой заменой (R18)")
    func trailingCommaGivesTerm() throws {
        let parsed = try parse("word,replacement\nOpenAI,\n")

        #expect(parsed.skipped.isEmpty)
        #expect(parsed.rows == [ParsedRow(line: 2, word: "OpenAI", replacement: "")])

        // Разобранная строка обязана быть пригодна к превращению в запись словаря:
        // пустая замена — это термин, а не брак.
        let entry = VocabularyEntry(word: parsed.rows[0].word, replacement: parsed.rows[0].replacement)
        #expect(entry.isValid)
        #expect(entry.isTerm)
    }

    /// RFC 4180 п.4 прямо запрещает обрезать пробелы в полях, и для словаря замен это
    /// существенно: обрезка на этапе разбора необратима, а нормализация — забота слияния,
    /// которое видит обе стороны сравнения (Pitfall 13).
    @Test("пробелы внутри полей не обрезаются (Pitfall 13)")
    func spacesInsideFieldsArePreserved() throws {
        let parsed = try parse("word,replacement\n super whisper , Superwhisper \n")

        #expect(parsed.rows == [
            ParsedRow(line: 2, word: " super whisper ", replacement: " Superwhisper ")
        ])
    }

    @Test("строка с пустым искомым пропускается с причиной, остальные импортируются")
    func rowWithEmptyWordIsSkipped() throws {
        let parsed = try parse("word,replacement\n,orphan\n   ,spaces\nalpha,a\n")

        #expect(parsed.rows == [ParsedRow(line: 4, word: "alpha", replacement: "a")])
        #expect(parsed.skipped.map(\.line) == [2, 3])
        #expect(parsed.skipped.allSatisfy { !$0.reason.isEmpty })
    }

    // MARK: - Пропуск нечитаемых строк (R24, AC17)

    @Test("строка с тремя колонками пропускается с номером и причиной, остальные импортируются (AC17, R24)")
    func rowWithThreeColumnsIsSkipped() throws {
        let parsed = try parse("word,replacement\nalpha,a\nbroken,b,extra\ngamma,g\n")

        #expect(parsed.rows.map(\.word) == ["alpha", "gamma"])
        #expect(parsed.skipped.count == 1)
        #expect(parsed.skipped.first?.line == 3)

        let reason = try #require(parsed.skipped.first?.reason)
        #expect(reason.localizedCaseInsensitiveContains("column"))
        #expect(reason.contains("3"), "причина обязана называть, сколько колонок нашлось")
    }

    // MARK: - Кодировки (R22, AC18)

    @Test("UTF-16LE с BOM разбирается, а не отклоняется как бинарный (R22)")
    func utf16LittleEndianWithMarkIsParsed() throws {
        let text = "word,replacement\r\nOpenAI,\r\nкекосо,Kekoso\r\n"
        let body = try #require(text.data(using: .utf16LittleEndian))
        let data = Data([0xFF, 0xFE]) + body

        let parsed = try parse(data)

        #expect(parsed.skipped.isEmpty)
        #expect(parsed.rows == [
            ParsedRow(line: 2, word: "OpenAI", replacement: ""),
            ParsedRow(line: 3, word: "кекосо", replacement: "Kekoso")
        ])
    }

    @Test("UTF-8 с BOM: маркер не приклеивается к первому заголовку (R22, Pitfall 2)")
    func utf8WithMarkKeepsHeaderRecognizable() throws {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("word,replacement\nкот,пёс\n".utf8)

        let parsed = try parse(data)

        // Если BOM останется в первом поле, заголовок не опознается и уедет в записи.
        #expect(parsed.rows == [ParsedRow(line: 2, word: "кот", replacement: "пёс")])
    }

    @Test("неуверенное определение кодировки отдаётся наружу как отказ с причиной (R22, AC18)")
    func uncertainEncodingIsReportedAsRejection() throws {
        // BOM UTF-16LE и нечётный остаток — файл обрезан; детектор обязан сказать «не знаю».
        let data = Data([0xFF, 0xFE, 0x41])
        guard case let .uncertain(reason) = TextEncodingDetector.decode(data) else {
            Issue.record("подготовка теста сломалась: детектор больше не считает эти байты неуверенным случаем")
            return
        }

        // Причина проходит наружу дословно: это готовая строка для показа человеку,
        // и подменять её общим «файл не прочитан» значило бы обокрасть пользователя.
        #expect(VocabularyLogic.parseCSV(data) == .rejected(reason: reason))
    }

    // MARK: - Сверка с независимым эталоном

    /// Корпус подобран заведомо строковым, и типы колонок заданы явно: `TabularData`
    /// приводит `007` к `Int 7`, а поле из пробелов — к `nil`, и без этого тест падал бы
    /// не на дефекте парсера, а на выводе типов эталона.
    @Test("на строковом корпусе результат совпадает с разбором через TabularData")
    func matchesTabularDataOnStringCorpus() throws {
        let lines: [String] = [
            "word,replacement",
            "kekoso,Kekoso",
            "\"hello, world\",greeting",
            "007,agent",
            "\"quote\"\"inside\",q"
        ]
        // Без завершающего перевода строки — заодно сверяем с эталоном и этот случай.
        let corpus: String = lines.joined(separator: "\n")
        let data = Data(corpus.utf8)

        let parsed = try parse(data)

        let types: [String: CSVType] = ["word": .string, "replacement": .string]
        let options = CSVReadingOptions(hasHeaderRow: true)
        let frame: DataFrame = try DataFrame(csvData: data, types: types, options: options)
        let referenceWords: [String?] = Array(frame["word", String.self])
        let referenceReplacements: [String?] = Array(frame["replacement", String.self])

        let ourWords: [String?] = parsed.rows.map { $0.word }
        let ourReplacements: [String?] = parsed.rows.map { $0.replacement }

        #expect(ourWords == referenceWords)
        #expect(ourReplacements == referenceReplacements)
        #expect(parsed.rows.count == 4)
    }
    // MARK: - Импорт по согласию при неопознанной кодировке (AC18)

    @Test("без согласия человека файл с неопознанной кодировкой отклоняется (R22)")
    func uncertainEncodingIsRejectedByDefault() {
        let data = "word,replacement\ncafé,coffee\n".data(using: .macOSRoman) ?? Data()

        // Предусловие: файл действительно непонятной кодировки, а не просто битый.
        guard case .uncertain = TextEncodingDetector.decode(data) else {
            Issue.record("ожидалось .uncertain — вход подобран неверно")
            return
        }

        guard case let .rejected(reason) = VocabularyLogic.parseCSV(data) else {
            Issue.record("ожидался отказ без согласия человека")
            return
        }

        #expect(!reason.isEmpty)
    }

    @Test("с согласия человека тот же файл импортируется, а не отказывает повторно (AC18)")
    func uncertainEncodingIsImportedAfterConfirmation() {
        let data = "word,replacement\ncafé,coffee\n".data(using: .macOSRoman) ?? Data()

        guard case let .parsed(rows, skipped) = VocabularyLogic.parseCSV(
            data,
            acceptingUncertainEncoding: true
        ) else {
            Issue.record("подтверждение обязано приводить к импорту, а не к тому же отказу")
            return
        }

        #expect(skipped.isEmpty)
        #expect(rows.count == 1)
        // Замена читается верно — портится только искомое, где стоял непонятный байт.
        #expect(rows.first?.replacement == "coffee")
    }

    @Test("согласие не спасает байты, которые не читаются вообще ничем")
    func confirmationDoesNotRescueUnreadableBytes() {
        guard case .rejected = VocabularyLogic.parseCSV(
            Data([0x98, 0xFF]),
            acceptingUncertainEncoding: true
        ) else {
            Issue.record("соглашаться не на что — ожидался отказ")
            return
        }
    }
}

/// Отказ от файла целиком и вход разбора с уже готовым итогом определения кодировки.
///
/// Отдельный сьют, а не ещё один раздел выше: там проверяется, как читается годный файл,
/// здесь — как разбор говорит «нет» и как он не делает лишнюю работу.
@Suite("Отказ от файла словаря целиком и готовый итог кодировки")
struct VocabularyCSVRejectionTests {
    private typealias ParsedRow = VocabularyLogic.ParsedRow

    /// Причина отказа от файла целиком; `nil` — файл был принят.
    private func rejection(_ data: Data) -> String? {
        guard case let .rejected(reason) = VocabularyLogic.parseCSV(data) else { return nil }
        return reason
    }

    // MARK: - Отказ от файла целиком

    @Test("бинарные данные отклоняются по NUL в декодированном тексте, а не по NUL в байтах")
    func binaryDataIsRejected() throws {
        // Проверка живёт после декодирования намеренно: UTF-16LE — это ASCII вперемешку
        // с нулевыми байтами, и байтовая проверка отвергала бы ровно тот экспорт
        // «Unicode Text» из Excel, который R22 обязывает принимать (см. тест выше).
        // Здесь же NUL остаётся NUL'ом и после декодирования — это настоящий бинарник.
        let data = Data([0xFF, 0xFE]) + Data([0x00, 0x00, 0x41, 0x00, 0x00, 0x00])

        let reason = try #require(rejection(data), "бинарные данные обязаны отклоняться целиком")
        #expect(!reason.isEmpty)
    }

    @Test("данные сверх мягкого предела отклоняются целиком")
    func oversizedDataIsRejected() throws {
        let data = Data(repeating: 0x61, count: VocabularyLogic.maxCSVByteCount + 1)

        let reason = try #require(rejection(data), "файл сверх предела обязан отклоняться")
        #expect(reason.localizedCaseInsensitiveContains("large"))
    }

    /// Предел проверяется дважды: панелью — по размеру файла на диске, до чтения байтов,
    /// и разбором — по самим байтам. Формулировка отказа обязана быть одна: две разъедутся
    /// при первой же правке предела, и человек получит разные ответы на один и тот же файл.
    @Test("отказ по размеру до чтения дословно совпадает с отказом разбора")
    func earlyOversizeRejectionMatchesParseRejection() throws {
        #expect(VocabularyLogic.oversizeRejection(forByteCount: VocabularyLogic.maxCSVByteCount) == nil)

        let overLimit = VocabularyLogic.maxCSVByteCount + 1
        let early = try #require(
            VocabularyLogic.oversizeRejection(forByteCount: overLimit),
            "размер сверх предела обязан давать причину отказа до чтения файла"
        )
        let late = try #require(rejection(Data(repeating: 0x61, count: overLimit)))

        #expect(early == late)
    }

    // MARK: - Разбор с готовым итогом определения кодировки (REV-9)

    @Test("разбор с уже полученным итогом детектора даёт то же, что и разбор по байтам")
    func parseWithPreparedOutcomeMatchesPlainParse() throws {
        let text = "word;replacement\r\nкекосо;Kekoso\r\nпривет;здравствуйте\r\n"
        let data = try #require(text.data(using: .windowsCP1251))

        let outcome = TextEncodingDetector.decode(data)

        #expect(VocabularyLogic.parseCSV(data, decodedAs: outcome) == VocabularyLogic.parseCSV(data))
    }

    /// Тест обязан падать, если разбор снова спросит детектор: переданный текст и байты здесь
    /// расходятся намеренно, и второй прогон определения дал бы «beta».
    @Test("переданный текст берётся как есть, а не определяется по байтам заново")
    func preparedTextIsUsedInsteadOfSecondDetection() {
        let result = VocabularyLogic.parseCSV(
            Data("beta,b\n".utf8),
            decodedAs: .decoded("alpha,a\n", encoding: .utf8)
        )

        #expect(result == .parsed(rows: [ParsedRow(line: 1, word: "alpha", replacement: "a")], skipped: []))
    }
}
