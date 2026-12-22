//
//  VocabularyMergeTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

// MARK: - Помощники

/// Строка «из файла» в том виде, в каком её отдаёт разбор CSV: поля не нормализованы.
private func row(_ line: Int, _ word: String, _ replacement: String = "") -> VocabularyLogic.ParsedRow {
    VocabularyLogic.ParsedRow(line: line, word: word, replacement: replacement)
}

/// Десять строк «файла» — тот самый файл из AC14/AC15.
private func tenRows() -> [VocabularyLogic.ParsedRow] {
    (1...10).map { index in
        row(index + 1, "word\(index)", "replacement\(index)")
    }
}

@Suite("Слияние импорта словаря")
struct VocabularyMergeTests {
    @Test("Слияние в пустой словарь добавляет все записи")
    func mergeIntoEmptyAddsEverything() throws {
        let outcome = VocabularyLogic.merge(existing: [], imported: tenRows())

        #expect(outcome.added == 10)
        #expect(outcome.updated == 0)
        #expect(outcome.unchanged == 0)
        #expect(outcome.skipped.isEmpty)
        #expect(outcome.entries.count == 10)

        let first = try #require(outcome.entries.first)
        #expect(first.word == "word1")
        #expect(first.replacement == "replacement1")
        #expect(first.source == .imported)
    }

    @Test("Повторный импорт того же файла: обновлено 2, без изменений 8, ничего не потеряно")
    func repeatedImportUpdatesOnlyChangedRows() throws {
        let existing = VocabularyLogic.merge(existing: [], imported: tenRows()).entries

        var rows = tenRows()
        rows[2] = row(4, "word3", "новая замена 3")
        rows[7] = row(9, "word8", "новая замена 8")

        let outcome = VocabularyLogic.merge(existing: existing, imported: rows)

        #expect(outcome.added == 0)
        #expect(outcome.updated == 2)
        #expect(outcome.unchanged == 8)
        #expect(outcome.entries.count == 10)

        let changed = try #require(outcome.entries.first { $0.matchKey == "word3" })
        #expect(changed.replacement == "новая замена 3")

        let untouched = try #require(outcome.entries.first { $0.matchKey == "word5" })
        #expect(untouched.replacement == "replacement5")
    }

    @Test("Совпадение искомого регистронезависимо: «openai» обновляет «OpenAI», а не дублирует")
    func caseInsensitiveMatchUpdatesInsteadOfDuplicating() throws {
        let existing = [VocabularyEntry(word: "OpenAI", replacement: "ОпенЭйАй", source: .manual)]

        let outcome = VocabularyLogic.merge(existing: existing, imported: [row(1, "openai", "ОупенЭйАй")])

        #expect(outcome.added == 0)
        #expect(outcome.updated == 1)
        #expect(outcome.unchanged == 0)
        #expect(outcome.entries.count == 1)

        let entry = try #require(outcome.entries.first)
        #expect(entry.word == "openai")
        #expect(entry.replacement == "ОупенЭйАй")
    }

    @Test("Обновление сохраняет id, createdAt и происхождение записи")
    func updateKeepsIdentity() throws {
        let created = Date(timeIntervalSince1970: 1_000)
        let original = VocabularyEntry(
            word: "OpenAI",
            replacement: "ОпенЭйАй",
            createdAt: created,
            source: .manual
        )

        let outcome = VocabularyLogic.merge(existing: [original], imported: [row(1, "OpenAI", "ОупенЭйАй")])

        let entry = try #require(outcome.entries.first)
        #expect(entry.id == original.id)
        #expect(entry.createdAt == created)
        #expect(entry.source == .manual)
    }

    @Test("Дубликат внутри файла: побеждает последняя строка, перекрытие видно в счётчике")
    func lastDuplicateRowWins() throws {
        let rows = [row(2, "OpenAI", "первая"), row(3, "openai", "вторая")]

        let outcome = VocabularyLogic.merge(existing: [], imported: rows)

        #expect(outcome.entries.count == 1)
        #expect(outcome.added == 1)
        #expect(outcome.updated == 1)
        #expect(outcome.unchanged == 0)

        let entry = try #require(outcome.entries.first)
        #expect(entry.word == "openai")
        #expect(entry.replacement == "вторая")
    }

    @Test("Дубликат внутри файла без изменений считается неизменённым, а не пропущенным")
    func identicalDuplicateRowCountsAsUnchanged() {
        let rows = [row(2, "OpenAI", "ОпенЭйАй"), row(3, "OpenAI", "ОпенЭйАй")]

        let outcome = VocabularyLogic.merge(existing: [], imported: rows)

        #expect(outcome.added == 1)
        #expect(outcome.updated == 0)
        #expect(outcome.unchanged == 1)
        #expect(outcome.skipped.isEmpty)
        #expect(outcome.entries.count == 1)
    }

    @Test("Неразрывный пробел и двойные пробелы не создают дубликат")
    func normalizationPreventsDuplicates() {
        let existing = [VocabularyEntry(word: "super whisper", replacement: "Kekoso")]

        let outcome = VocabularyLogic.merge(
            existing: existing,
            imported: [row(2, "super\u{00A0}whisper", "Kekoso")]
        )

        #expect(outcome.added == 0)
        #expect(outcome.unchanged == 1)
        #expect(outcome.entries.count == 1)
    }

    @Test("Новая запись ложится в словарь нормализованной")
    func newEntryIsStoredNormalized() throws {
        let outcome = VocabularyLogic.merge(existing: [], imported: [row(2, "  Open   AI ", " Опен  ЭйАй ")])

        let entry = try #require(outcome.entries.first)
        #expect(entry.word == "Open AI")
        #expect(entry.replacement == "Опен ЭйАй")
    }

    @Test("Строка без пригодного искомого пропускается с номером и причиной")
    func rowWithoutUsableWordIsSkipped() throws {
        let rows = [row(2, "OpenAI", "ОпенЭйАй"), row(3, "\u{00A0}", "что-то")]

        let outcome = VocabularyLogic.merge(existing: [], imported: rows)

        #expect(outcome.added == 1)
        #expect(outcome.updated == 0)
        #expect(outcome.unchanged == 0)
        #expect(outcome.entries.count == 1)

        let skipped = try #require(outcome.skipped.first)
        #expect(outcome.skipped.count == 1)
        #expect(skipped.line == 3)
        #expect(!skipped.reason.isEmpty)
    }

    @Test("Существующие записи сохраняют порядок, новые уходят в конец")
    func existingOrderIsPreserved() {
        let existing = [
            VocabularyEntry(word: "первая", replacement: "one"),
            VocabularyEntry(word: "вторая", replacement: "two")
        ]

        let outcome = VocabularyLogic.merge(existing: existing, imported: [row(2, "третья", "three")])

        #expect(outcome.entries.map(\.word) == ["первая", "вторая", "третья"])
    }

    @Test("Строки, не разобранные при чтении файла, доезжают до итога в порядке номеров")
    func parseSkippedRowsReachOutcome() {
        let parseSkipped = [VocabularyLogic.SkippedRow(line: 5, reason: "Broken row.")]
        let rows = [row(2, "OpenAI", "ОпенЭйАй"), row(9, " ", "потеряшка")]

        let outcome = VocabularyLogic.merge(existing: [], imported: rows, skipped: parseSkipped)

        #expect(outcome.skipped.map(\.line) == [5, 9])
        #expect(outcome.skipped.first?.reason == "Broken row.")
    }

    @Test("Каждая разобранная строка учтена ровно один раз")
    func everyRowIsCountedOnce() {
        let existing = [VocabularyEntry(word: "OpenAI", replacement: "ОпенЭйАй")]
        let rows = [
            row(2, "OpenAI", "ОпенЭйАй"),   // без изменений
            row(3, "openai", "другая"),     // обновление
            row(4, "Kekoso", "Кекосо"),     // добавление
            row(5, "  ", "мусор")           // пропуск
        ]

        let outcome = VocabularyLogic.merge(existing: existing, imported: rows)
        let counted = outcome.added + outcome.updated + outcome.unchanged + outcome.skipped.count

        #expect(counted == rows.count)
    }

    @Test("Файл с битой третьей строкой: остальное импортировано, строка 3 в отчёте")
    func brokenThirdLineIsReportedButRestIsImported() throws {
        let csv = """
            word,replacement
            OpenAI,ОпенЭйАй
            Kekoso,Кекосо,лишняя колонка
            super whisper,Kekoso
            """
        let data = try #require(csv.data(using: .utf8))

        guard case let .parsed(rows, skipped) = VocabularyLogic.parseCSV(data) else {
            Issue.record("Файл должен разбираться, а не отклоняться целиком")
            return
        }

        let outcome = VocabularyLogic.merge(existing: [], imported: rows, skipped: skipped)
        let report = VocabularyLogic.report(for: outcome)

        #expect(outcome.added == 2)
        #expect(outcome.entries.map(\.word) == ["OpenAI", "super whisper"])
        #expect(outcome.skipped.map(\.line) == [3])
        #expect(report.contains("Line 3: "))
        #expect(report.contains("found 3"))
    }

    @Test("Повтор по ключу в словаре: правка попадает в ту запись, которую применяет диктовка")
    func duplicateInExistingIsHealedBeforeMerge() throws {
        // Повтор на диске — не выдумка: файл правят руками, а старые файлы правила
        // уникальности не знали (R29). Пока слияние адресовало первую запись, а компиляция
        // применяла последнюю, человек получал «updated» на правку, которой не чувствовал.
        let existing = [
            VocabularyEntry(word: "OpenAI", replacement: "первая", source: .manual),
            VocabularyEntry(word: "Kekoso", replacement: "Кекосо", source: .manual),
            VocabularyEntry(word: "openai", replacement: "вторая", source: .imported)
        ]

        let outcome = VocabularyLogic.merge(existing: existing, imported: [row(2, "OpenAI", "третья")])

        #expect(outcome.added == 0)
        #expect(outcome.updated == 1)
        #expect(outcome.unchanged == 0)
        // Схлопывание не касается счётчиков: они считают строки файла, а не записи словаря.
        #expect(outcome.added + outcome.updated + outcome.unchanged + outcome.skipped.count == 1)

        #expect(outcome.entries.map(\.matchKey) == ["openai", "kekoso"])

        let compiled = try #require(VocabularyLogic.compile(outcome.entries))
        #expect(VocabularyLogic.apply(compiled, to: "тут openai внутри") == "тут третья внутри")
    }

    @Test("Слияние и компиляция сходятся на одной записи даже без единой строки импорта")
    func mergeAndCompileAgreeOnDuplicate() throws {
        let existing = [
            VocabularyEntry(word: "OpenAI", replacement: "первая"),
            VocabularyEntry(word: "openai", replacement: "вторая")
        ]

        let outcome = VocabularyLogic.merge(existing: existing, imported: [])
        let visible = try #require(outcome.entries.first)

        #expect(outcome.entries.count == 1)

        // Слева — что увидит человек в списке после ближайшей записи словаря на диск,
        // справа — что применяет диктовка к нетронутому файлу. Разойтись они не имеют права.
        let compiled = try #require(VocabularyLogic.compile(existing))
        #expect(VocabularyLogic.apply(compiled, to: "openai") == visible.replacement)
        #expect(visible.replacement == "вторая")
    }
}

@Suite("Отчёт об импорте словаря")
struct VocabularyMergeReportTests {
    private func outcome(
        added: Int = 0,
        updated: Int = 0,
        unchanged: Int = 0,
        skipped: [VocabularyLogic.SkippedRow] = []
    ) -> VocabularyLogic.MergeOutcome {
        VocabularyLogic.MergeOutcome(
            entries: [],
            added: added,
            updated: updated,
            unchanged: unchanged,
            skipped: skipped
        )
    }

    @Test("Отчёт различает неизменённые записи и непрочитанные строки")
    func reportSeparatesUnchangedFromSkipped() {
        let skipped = [VocabularyLogic.SkippedRow(line: 3, reason: "Expected 2 columns.")]
        let report = VocabularyLogic.report(for: outcome(updated: 2, unchanged: 8, skipped: skipped))

        #expect(report.contains("2 entries updated"))
        #expect(report.contains("8 entries unchanged"))
        #expect(report.contains("1 line could not be read:"))
        #expect(report.contains("Line 3: Expected 2 columns."))
        // Восемь неизменённых записей — не восемь непрочитанных строк: если отчёт
        // смешает эти числа, человек не поймёт, импортировался его файл или нет.
        #expect(!report.contains("8 lines"))
        #expect(!report.contains("8 entries could not be read"))
    }

    @Test("Обновление названо «updated», а не «added»")
    func reportSaysUpdatedNotAdded() {
        let report = VocabularyLogic.report(for: outcome(updated: 1))

        #expect(report.contains("1 entry updated."))
        #expect(!report.contains("added"))
    }

    @Test("Единственное число: «1 entry», а не «1 entries»")
    func reportUsesSingularForm() {
        let single = VocabularyLogic.report(for: outcome(added: 1))
        let plural = VocabularyLogic.report(for: outcome(added: 2))

        #expect(single == "1 entry added.")
        #expect(plural == "2 entries added.")
    }

    @Test("Отчёт перечисляет все три счётчика разобранных строк")
    func reportListsAllThreeCounters() {
        let report = VocabularyLogic.report(for: outcome(added: 3, updated: 2, unchanged: 1))

        #expect(report == "3 entries added, 2 entries updated, 1 entry unchanged.")
    }

    @Test("Пустой файл и файл из одних битых строк объясняются по-разному")
    func emptyImportIsExplained() {
        let nothing = VocabularyLogic.report(for: outcome())
        let skipped = [VocabularyLogic.SkippedRow(line: 2, reason: "The word column is empty.")]
        let allBroken = VocabularyLogic.report(for: outcome(skipped: skipped))

        #expect(nothing == "Nothing to import: the file has no entries.")
        #expect(allBroken.hasPrefix("No entries imported."))
        #expect(allBroken.contains("Line 2: The word column is empty."))
        #expect(nothing != allBroken)
    }

    @Test("Длинный список пропущенных строк усечён, но их число названо целиком")
    func longSkippedListIsTruncated() {
        let limit = VocabularyLogic.maxReportedSkippedLines
        let skipped = (1...(limit + 2)).map {
            VocabularyLogic.SkippedRow(line: $0, reason: "Broken row.")
        }

        let report = VocabularyLogic.report(for: outcome(added: 1, skipped: skipped))
        let listed = report.components(separatedBy: "\n").filter { $0.hasPrefix("Line ") }

        #expect(report.contains("\(limit + 2) lines could not be read:"))
        #expect(listed.count == limit)
        #expect(report.contains("…and 2 more lines."))
    }
}
