//
//  VocabularyMerge.swift
//  Kekoso
//

import Foundation

// MARK: - Итог слияния

/// `nonisolated` на расширении обязательно и не дублирует пометку самого `enum`: при
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` изоляция типа на расширение не
/// распространяется (см. `.planning/memory/conventions.md ## Изоляция акторов`).
nonisolated extension VocabularyLogic {
    /// Итог слияния импорта в словарь: новый словарь целиком плюс всё, что нужно отчёту (R25).
    ///
    /// Счётчиков разобранных строк три, а не два, и это принципиально. `skipped` по R24 —
    /// строка, которую **не удалось прочитать**: у неё есть номер и причина. `unchanged` —
    /// строка, прочитанная прекрасно, просто ничего не меняющая. Без отдельного поля отчёт
    /// AC15 («обновлено 2, остальные 8 как были») пришлось бы выражать через `skipped`,
    /// и одно и то же слово в отчёте означало бы то «строка 3 битая, вот почему» (AC17),
    /// то «строка 3 без изменений». Человек после такого отчёта не знает, импортировался
    /// его файл или нет.
    ///
    /// Инвариант, на который опирается отчёт: `added + updated + unchanged + skipped.count`
    /// равно числу строк, отданных на слияние вместе с пропущенными при разборе. Каждая
    /// строка файла учтена ровно один раз — иначе суммы в отчёте не сходятся с файлом,
    /// который человек видит в редакторе.
    nonisolated struct MergeOutcome: Sendable, Equatable {
        /// Словарь целиком, готовый к записи через `VocabularyStoring.replaceAll`.
        let entries: [VocabularyEntry]
        /// Строк, добавивших новую запись.
        let added: Int
        /// Строк, изменивших существующую запись.
        let updated: Int
        /// Строк, повторивших то, что уже было в словаре.
        let unchanged: Int
        /// Строки, которые прочитать не удалось: номер и причина (R24, AC17).
        let skipped: [SkippedRow]
    }

    // MARK: - Слияние

    /// Сливает импортированные строки в текущий словарь: импорт побеждает (R23).
    ///
    /// Совпадение ищется по `matchKey` — регистронезависимо и после нормализации пробелов
    /// (R2), поэтому «openai» из файла обновляет «OpenAI» из словаря, а не создаёт дубликат
    /// (AC13). У обновляемой записи `id`, `createdAt` и `source` сохраняются: обновление —
    /// это правка записи, а не её удаление с добавлением заново, и в интерфейсе она обязана
    /// остаться на своём месте, а не всплыть как новая.
    ///
    /// Дубликаты внутри одного файла разрешаются тем же правилом «импорт побеждает»: строки
    /// применяются по порядку, последняя выигрывает, а перекрытая учитывается счётчиком
    /// (`updated` — если она что-то поменяла, `unchanged` — если повторила саму себя).
    /// Молча выбрасывать её нельзя: тогда сумма счётчиков перестанет сходиться с числом
    /// строк файла.
    ///
    /// Повтор по ключу, уже лежавший в словаре до слияния (файл правили руками, файл писала
    /// версия без правила уникальности), схлопывается на входе — `collapsingDuplicates`.
    /// Иначе слияние и компиляция разошлись бы в том, какая из двух записей «настоящая»:
    /// человек правит видимую первую, а диктовка применяет вторую. Счётчиков это не касается,
    /// они считают строки файла, а не записи словаря, — инвариант «каждая строка учтена ровно
    /// один раз» держится по-прежнему.
    ///
    /// - Parameters:
    ///   - existing: текущий словарь; порядок записей сохраняется, новые уходят в конец.
    ///   - imported: строки, разобранные из файла, **как есть** — нормализация здесь, потому
    ///     что только слияние видит обе стороны сравнения (`VocabularyCSV` поля не трогает).
    ///   - skipped: строки, не прочитанные ещё на разборе. Параметр со значением по умолчанию,
    ///     а не отдельный аргумент отчёта: `MergeOutcome.skipped` обязан быть полным списком
    ///     непрочитанного, иначе отчёт покажет только часть проблем файла (R25, AC17).
    ///   - source: происхождение **новых** записей. По умолчанию `.imported`; ручное
    ///     добавление одной записи идёт через это же слияние (оно даёт «updated» вместо
    ///     дубликата, AC13) и обязано иметь возможность назвать себя `.manual` — иначе
    ///     происхождение записи будет тихо соврано.
    static func merge(
        existing: [VocabularyEntry],
        imported: [ParsedRow],
        skipped: [SkippedRow] = [],
        source: VocabularyEntry.Source = .imported
    ) -> MergeOutcome {
        var merger = Merger(existing: collapsingDuplicates(existing), source: source)

        for row in imported {
            merger.consume(row)
        }

        return merger.outcome(parseSkipped: skipped)
    }

    /// Состояние слияния, вынесенное в отдельный тип: словарь, индекс по ключу и три
    /// счётчика обязаны меняться согласованно, а держать их локальными переменными одной
    /// функции — верный способ однажды добавить ветку и забыть про индекс.
    private nonisolated struct Merger {
        private var entries: [VocabularyEntry]
        /// `matchKey` → позиция в `entries`. Позиция, а не сама запись: обновление обязано
        /// попасть на своё место в словаре, а не в конец.
        private var indexByKey: [String: Int]
        private let source: VocabularyEntry.Source

        private var added = 0
        private var updated = 0
        private var unchanged = 0
        private var skipped: [SkippedRow] = []

        init(existing: [VocabularyEntry], source: VocabularyEntry.Source) {
            entries = existing
            self.source = source

            var index: [String: Int] = [:]
            // Повторов по ключу здесь уже нет: `merge` схлопывает словарь до сборки. Если
            // такая запись всё же появится (кто-то соберёт `Merger` мимо `merge`), адресуется
            // **последняя** — то же правило, что у `compile`. Индекс обязан указывать на ту
            // запись, которую применяет диктовка, иначе правка уйдёт в невидимую копию,
            // а человек прочитает «updated» про изменение, которого не почувствует.
            for (offset, entry) in existing.enumerated() {
                index[entry.matchKey] = offset
            }
            indexByKey = index
        }

        mutating func consume(_ row: ParsedRow) {
            let word = VocabularyEntry.normalizedText(row.word)

            // Разбор отсеивает пустое искомое, но слияние вызывается и не из разбора
            // (ручное добавление), а «одни пробелы» и одиночный неразрывный пробел
            // выглядят как слово ровно до нормализации. Пропуск с номером строки — чтобы
            // строка не исчезла из отчёта в никуда (R24).
            guard !word.isEmpty else {
                skipped.append(SkippedRow(line: row.line, reason: Rejection.unusableWord))
                return
            }

            let replacement = VocabularyEntry.normalizedText(row.replacement)
            apply(word: word, replacement: replacement)
        }

        private mutating func apply(word: String, replacement: String) {
            let key = VocabularyEntry.matchKey(for: word)

            guard let index = indexByKey[key] else {
                indexByKey[key] = entries.count
                entries.append(VocabularyEntry(word: word, replacement: replacement, source: source))
                added += 1
                return
            }

            let current = entries[index]
            // Сравнение с полями записи как есть, а не с их нормализованной формой: запись
            // из старого файла могла лежать ненормализованной, и тогда «то же самое» из
            // импорта обязано её переписать — иначе она останется грязной навсегда.
            guard current.word != word || current.replacement != replacement else {
                unchanged += 1
                return
            }

            entries[index] = VocabularyEntry(
                id: current.id,
                word: word,
                replacement: replacement,
                createdAt: current.createdAt,
                source: current.source
            )
            updated += 1
        }

        func outcome(parseSkipped: [SkippedRow]) -> MergeOutcome {
            var allSkipped: [SkippedRow] = parseSkipped + skipped
            // По номеру строки: человек читает отчёт рядом с файлом в редакторе, и порядок
            // «сначала всё, что не прочиталось при разборе, потом всё остальное» заставил бы
            // его прыгать по файлу вверх-вниз.
            allSkipped.sort { $0.line < $1.line }

            return MergeOutcome(
                entries: entries,
                added: added,
                updated: updated,
                unchanged: unchanged,
                skipped: allSkipped
            )
        }
    }

    // MARK: - Отчёт

    /// Сколько пропущенных строк отчёт перечисляет поимённо.
    ///
    /// Предел нужен, потому что отчёт — строка в панели импорта, а не лог: файл из чужой
    /// базы может дать сотни битых строк, и список на весь экран не помогает, а прячет
    /// главное — сколько записей всё-таки импортировалось. Общее число пропущенных при этом
    /// называется целиком, усечён только список.
    static var maxReportedSkippedLines: Int { 10 }

    /// Готовый текст отчёта об импорте (R25).
    ///
    /// Английский — как весь интерфейс приложения. Числа разнесены по двум фразам намеренно:
    /// первая говорит про записи (`entries`) — что стало со словарём, вторая про строки
    /// (`lines`) — что не удалось прочитать в файле. Одинаковое слово для обоих смыслов
    /// и есть та самая путаница, ради которой в `MergeOutcome` заведено поле `unchanged`.
    static func report(for outcome: MergeOutcome) -> String {
        var lines: [String] = [summaryLine(for: outcome)]
        lines.append(contentsOf: skippedLines(for: outcome.skipped))
        return lines.joined(separator: "\n")
    }

    /// Первая фраза: только ненулевые счётчики — «0 entries updated» ничего не сообщает,
    /// но крадёт внимание у того, что произошло на самом деле.
    private static func summaryLine(for outcome: MergeOutcome) -> String {
        var parts: [String] = []

        if outcome.added > 0 { parts.append(Localized.text("\(entryCount(outcome.added)) added")) }
        if outcome.updated > 0 { parts.append(Localized.text("\(entryCount(outcome.updated)) updated")) }
        if outcome.unchanged > 0 { parts.append(Localized.text("\(entryCount(outcome.unchanged)) unchanged")) }

        guard !parts.isEmpty else {
            // «В файле нечего импортировать» и «ни одна строка не прочиталась» — разные
            // новости: в первом случае человеку нечего чинить, во втором есть что (AC18).
            return outcome.skipped.isEmpty ? Report.nothingToImport : Report.noneImported
        }

        return parts.joined(separator: ", ") + "."
    }

    /// Вторая фраза плюс список: номер строки и причина, чтобы человек нашёл её в редакторе
    /// и понял, что править (R24, AC17).
    private static func skippedLines(for skipped: [SkippedRow]) -> [String] {
        guard !skipped.isEmpty else { return [] }

        var lines: [String] = [Localized.text("\(lineCount(skipped.count)) could not be read:")]

        for row in skipped.prefix(maxReportedSkippedLines) {
            lines.append(Localized.text("Line \(row.line): \(row.reason)"))
        }

        let hidden: Int = skipped.count - maxReportedSkippedLines
        if hidden > 0 {
            lines.append(hidden == 1 ? Report.oneMoreLine : Localized.text("…and \(hidden) more lines."))
        }

        return lines
    }

    private static func entryCount(_ count: Int) -> String {
        count == 1 ? Localized.text("1 entry") : Localized.text("\(count) entries")
    }

    private static func lineCount(_ count: Int) -> String {
        count == 1 ? Localized.text("1 line") : Localized.text("\(count) lines")
    }

    // MARK: - Тексты

    /// Строки отчёта (R25) — на языке интерфейса.
    private nonisolated enum Report {
        static var nothingToImport: String { Localized.text("Nothing to import: the file has no entries.") }
        static var noneImported: String { Localized.text("No entries imported.") }
        static var oneMoreLine: String { Localized.text("…and 1 more line.") }
    }

    /// Причина пропуска, которую может назвать только слияние: разбор поле не трогает,
    /// и «пусто по существу» выясняется лишь после нормализации.
    private nonisolated enum Rejection {
        static var unusableWord: String { Localized.text("The word column has no usable text.") }
    }
}
