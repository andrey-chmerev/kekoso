//
//  VocabularyExampleTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты файла-примера словаря (R17, AC23).
///
/// Пример — единственная документация формата, которую человек реально увидит, и сломать его
/// можно молча: убрать строку с кавычками «для простоты», потерять кириллицу при правке в
/// редакторе с другой кодировкой, случайно оставить термин без запятой. Поэтому здесь пример
/// прогоняется **тем же парсером, что и файлы пользователя**, и проверяется дважды: что
/// разобрались ровно те записи, которые видны в файле глазами, и что каждое неочевидное место
/// формата в нём по-прежнему представлено. Первая проверка ловит порчу данных, вторая — порчу
/// замысла: пример, разбирающийся без ошибок, но уже ничего не объясняющий.
@Suite("Файл-пример словаря (VocabularyExample)")
struct VocabularyExampleTests {
    private typealias ParsedRow = VocabularyLogic.ParsedRow
    private typealias SkippedRow = VocabularyLogic.SkippedRow

    // MARK: - Помощники

    private struct Parsed {
        let rows: [ParsedRow]
        let skipped: [SkippedRow]

        init?(_ result: VocabularyLogic.CSVParseResult) {
            guard case let .parsed(rows, skipped) = result else { return nil }
            self.rows = rows
            self.skipped = skipped
        }
    }

    /// Разбор примера ровно из тех байтов, которые уходят на диск.
    private func parseExample() throws -> Parsed {
        try #require(Parsed(VocabularyLogic.parseCSV(VocabularyExample.data)), "пример отклонён целиком")
    }

    /// Тип диапазона задан явно: без него литералы вывелись бы в `String`, и сравнение
    /// поехало бы по правилам сравнения строк вместо кодов скаляров.
    private func containsCyrillic(_ text: String) -> Bool {
        let cyrillic: ClosedRange<Unicode.Scalar> = "\u{0400}"..."\u{04FF}"
        return text.unicodeScalars.contains { cyrillic.contains($0) }
    }

    /// Записи, которые видны в файле глазами, с физическими номерами строк.
    private var expectedRows: [ParsedRow] {
        [
            ParsedRow(line: 2, word: "kekoso", replacement: "Kekoso"),
            ParsedRow(line: 3, word: "OpenAI", replacement: ""),
            ParsedRow(line: 4, word: "speech to text", replacement: "speech-to-text"),
            ParsedRow(line: 5, word: "best regards", replacement: "Best regards, Alex"),
            ParsedRow(line: 6, word: "кекосо", replacement: "Kekoso"),
            ParsedRow(line: 7, word: "нейронка", replacement: "нейросеть")
        ]
    }

    // MARK: - Пример читается своим же парсером (AC23)

    @Test("пример разбирается без единой пропущенной строки (AC23)")
    func exampleParsesWithoutSkippedRows() throws {
        let parsed = try parseExample()

        #expect(parsed.skipped.isEmpty, "пропущены строки: \(parsed.skipped)")
    }

    @Test("разобранные записи — ровно те, что видны в файле (AC23)")
    func parsedRowsMatchWhatTheFileShows() throws {
        let parsed = try parseExample()

        // Сравнение целым списком, а не по количеству: выпавшая строка обязана валить тест
        // с показом того, что осталось, иначе пример можно урезать вдвое незаметно.
        #expect(parsed.rows == expectedRows)
    }

    @Test("сохранённый на диск пример импортируется этим же приложением (AC23)")
    func savedFileImportsBack() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(VocabularyExample.defaultFileName)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try VocabularyExample.data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let restored = try Data(contentsOf: url)
        let parsed = try #require(
            Parsed(VocabularyLogic.parseCSV(restored)),
            "сохранённый пример отклонён целиком"
        )

        #expect(parsed.rows == expectedRows)
        #expect(parsed.skipped.isEmpty)
    }

    // MARK: - Пример документирует формат (R17)

    @Test("первая строка — заголовок word,replacement и в словарь не попадает (R17)")
    func headerDocumentsColumns() throws {
        #expect(VocabularyExample.csv.hasPrefix("word,replacement\n"))

        let parsed = try parseExample()
        #expect(!parsed.rows.contains { $0.word.lowercased() == "word" })
    }

    @Test("есть термин с пустой заменой — видно, что так можно (R17, R18)")
    func showsTermWithEmptyReplacement() throws {
        let parsed = try parseExample()

        #expect(parsed.rows.contains { $0.word == "OpenAI" && $0.replacement.isEmpty })
    }

    @Test("есть многословное искомое — ради фраз словарь и нужен (R17)")
    func showsMultiWordSearchTerm() throws {
        let parsed = try parseExample()

        #expect(parsed.rows.contains { $0.word.split(separator: " ").count > 1 })
    }

    @Test("есть поле в кавычках с запятой внутри (R17, R19)")
    func showsQuotedFieldWithComma() throws {
        // Кавычки обязаны быть в исходном тексте, а запятая — дойти до разобранного поля:
        // порознь эти две проверки пропустили бы и запятую без кавычек, и кавычки без нужды.
        #expect(VocabularyExample.csv.contains("\""))

        let parsed = try parseExample()
        #expect(parsed.rows.contains { $0.replacement.contains(",") })
    }

    @Test("кириллица есть в обеих колонках — на ней видна порча кодировки (R17, R22)")
    func showsCyrillicInBothColumns() throws {
        let parsed = try parseExample()

        #expect(parsed.rows.contains { containsCyrillic($0.word) })
        #expect(parsed.rows.contains { containsCyrillic($0.replacement) })
    }

    // MARK: - Файл на диске

    @Test("имя файла по умолчанию — .csv (AC23)")
    func defaultFileNameIsCSV() {
        #expect(VocabularyExample.defaultFileName.hasSuffix(".csv"))
        #expect(VocabularyExample.defaultFileName.count > ".csv".count)
    }

    @Test("пример — валидный UTF-8 и завершается переводом строки")
    func exampleIsUTF8AndEndsWithNewline() throws {
        let decoded = try #require(String(data: VocabularyExample.data, encoding: .utf8))

        #expect(decoded == VocabularyExample.csv)
        // Файл без финального перевода строки парсер переживёт, но текстовые редакторы
        // и `git` считают такой файл незавершённым — пример не должен подавать пример.
        #expect(VocabularyExample.csv.hasSuffix("\n"))
        #expect(!VocabularyExample.csv.hasSuffix("\n\n"))
    }
}
