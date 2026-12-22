//
//  VocabularyViewLogic.swift
//  Kekoso
//

import Foundation

// MARK: - Логика

/// Чистые решения раздела `Vocabulary`: что означает отправка поля ввода, чем кончилось
/// ручное добавление записи, что делать с перетащенным файлом и какими словами раздел
/// объясняет себя (R2, R9a, R12, R13, R15).
///
/// Вьюха раздела не решает ничего: она читает эти функции и рисует результат. Иначе правило
/// «повторное искомое в другом регистре обновляет запись, а не создаёт вторую» (R2, AC13)
/// оказалось бы условием внутри `.onSubmit` и разошлось бы с тем же правилом на импорте —
/// поэтому ручное добавление здесь идёт через тот же `VocabularyLogic.merge`, что и импорт,
/// а не через собственный поиск дубликата.
///
/// `nonisolated`: чистые функции без побочных эффектов, тот же приём, что у
/// `TranscribeViewLogic` и `HistoryLogic`.
nonisolated enum VocabularyViewLogic {
    // MARK: - Отправка поля ввода (R12, AC12)

    /// Что значит нажатие в поле нового термина.
    ///
    /// Различать ⏎ и ⌘⏎ здесь уже не нужно и невозможно: `.onSubmit` про модификаторы ничего
    /// не знает, поэтому ⌘⏎ ловится скрытой `Button` с `.keyboardShortcut(.return, modifiers: .command)`,
    /// и сюда приходит уже разобранное намерение вместе с флагом. Значение — нормализованное
    /// искомое, чтобы вьюхе не пришлось повторять нормализацию перед сохранением.
    nonisolated enum SubmitIntent: Equatable {
        /// ⏎: сохранить запись без замены — термин (R9a).
        case addTerm(String)
        /// ⌘⏎: не сохранять, а перевести фокус к вводу замены для этого искомого.
        case editReplacement(String)
        /// Нажатие ни к чему не приводит.
        case ignore
    }

    /// Разбирает отправку поля ввода.
    ///
    /// Пустой ввод — `.ignore` при любом модификаторе, и «пусто» здесь означает «пусто после
    /// нормализации»: одни пробелы или единственный неразрывный пробел выглядят как слово
    /// ровно до `VocabularyEntry.normalizedText`. Без этого ⏎ по случайно нажатому пробелу
    /// создавал бы запись-призрак, которую в списке не видно, но она там есть.
    static func submitIntent(for input: String, isCommandPressed: Bool) -> SubmitIntent {
        let word = VocabularyEntry.normalizedText(input)
        guard !word.isEmpty else { return .ignore }
        return isCommandPressed ? .editReplacement(word) : .addTerm(word)
    }

    // MARK: - Ручное добавление (R2, R13, AC13)

    /// Итог ручного добавления: новый словарь целиком (готов уйти в `VocabularyStoring.replaceAll`)
    /// и то, что об этом сказать человеку.
    ///
    /// Исход и текст разнесены по разным полям намеренно: вьюхе нужен исход, чтобы решить,
    /// очищать ли поле и куда вести фокус, а человеку — фраза. Одно поле на оба смысла
    /// заставило бы вьюху разбирать строку обратно.
    nonisolated struct ManualEntryOutcome: Equatable {
        /// Словарь после добавления. При `.rejected` — исходный, нетронутый.
        let entries: [VocabularyEntry]
        let change: ManualEntryChange
        /// Английская фраза для показа под полем ввода.
        let message: String
    }

    /// Что произошло со словарём при ручном добавлении.
    ///
    /// `.unchanged` отделён от `.added` и `.updated` по той же причине, что и в
    /// `VocabularyLogic.MergeOutcome`: «записал то же самое» — не то же, что «записал новое»,
    /// и подпись «added» на повторе врала бы. `.rejected` — вовсе не запись: искомое
    /// оказалось пустым по существу.
    nonisolated enum ManualEntryChange: Equatable {
        case added
        case updated
        case unchanged
        case rejected
    }

    /// Добавляет одну запись, введённую руками, в текущий словарь.
    ///
    /// Через `VocabularyLogic.merge` с единственной строкой, а не собственным поиском по
    /// массиву: только так «openai» поверх «OpenAI» даёт `updated`, а не второй записью
    /// (R2, AC13), причём тем же кодом, что и импорт файла, — две копии этого правила
    /// неизбежно разъехались бы. `source: .manual`, чтобы происхождение записи не было
    /// тихо соврано `.imported`.
    ///
    /// - Parameters:
    ///   - word: искомое как его набрал человек — нормализация внутри слияния.
    ///   - replacement: замена; пустая означает термин (R9a).
    ///   - existing: текущий словарь.
    static func addEntry(
        word: String,
        replacement: String = "",
        to existing: [VocabularyEntry]
    ) -> ManualEntryOutcome {
        let row = VocabularyLogic.ParsedRow(line: 1, word: word, replacement: replacement)
        let outcome = VocabularyLogic.merge(existing: existing, imported: [row], source: .manual)
        return manualEntryOutcome(from: outcome, word: word)
    }

    /// Классифицирует уже готовый исход слияния в терминах ручного добавления — та же
    /// классификация, что раньше жила только внутри `addEntry`.
    ///
    /// Выделена отдельной функцией ради `VocabularyEditor.add(word:replacement:)`
    /// (`Core/VocabularyEditor.swift`, Task 21): сервис сам читает хранилище и сам вызывает
    /// `VocabularyLogic.merge` — второй раз повторять слияние здесь, чтобы получить те же
    /// текст и метку исхода, означало бы вторую реализацию одного и того же правила (R2, R10).
    /// `addEntry` продолжает работать как раньше: она чистая функция над переданным массивом
    /// и своей сигнатуры/поведения не меняет — эта функция лишь достаёт из неё общую часть.
    static func manualEntryOutcome(from outcome: VocabularyMergeOutcome, word: String) -> ManualEntryOutcome {
        let label = VocabularyEntry.normalizedText(word)

        if outcome.added > 0 {
            return ManualEntryOutcome(entries: outcome.entries, change: .added, message: Text.added(label))
        }
        if outcome.updated > 0 {
            return ManualEntryOutcome(entries: outcome.entries, change: .updated, message: Text.updated(label))
        }
        if outcome.unchanged > 0 {
            return ManualEntryOutcome(entries: outcome.entries, change: .unchanged, message: Text.unchanged(label))
        }

        // Единственная оставшаяся ветка — строку не удалось прочитать. Причина берётся из
        // слияния, а не сочиняется заново: там она уже сформулирована для отчёта импорта.
        let reason = outcome.skipped.first?.reason ?? Text.rejected
        return ManualEntryOutcome(entries: outcome.entries, change: .rejected, message: reason)
    }

    // MARK: - Перетаскивание файла (R13, AC19)

    /// Итог перетаскивания пачки файлов на раздел: что уйдёт в импорт и что сказать про
    /// остальное.
    ///
    /// Инвариант, который держат все ветки `evaluateDrop`: если `accepted == nil`, то
    /// `rejectionMessage != nil`. Иначе перетаскивание чужого файла кончалось бы ничем —
    /// человек видит, что файл «принят» анимацией системы, и ждёт импорта, которого не будет.
    /// Отказ при этом бывает и вместе с принятым файлом: из пачки берётся один файл, и про
    /// остальные обязано быть сказано вслух.
    nonisolated struct DropOutcome: Equatable {
        /// Файл, который пойдёт в импорт, — ровно один: импорт переписывает словарь целиком,
        /// и два файла подряд означали бы два отчёта об одном действии.
        let accepted: URL?
        /// Текст отказа; `nil` — отказывать было не в чем.
        let rejectionMessage: String?
    }

    /// Расширения, которые раздел принимает на импорт. `.txt` рядом с `.csv` потому, что
    /// разделитель определяется содержимым (R20), и экспорт из чужих словарей часто уезжает
    /// с расширением `.txt` при вполне читаемом содержимом.
    static let supportedImportExtensions = ["csv", "txt"]

    /// Разбирает перетащенную пачку: берётся первый подходящий файл, про всё остальное
    /// говорится вслух.
    ///
    /// Отклонённые делятся на две кучи, и это не педантизм: «формат не тот» и «за раз
    /// импортируется один файл» требуют от человека разного — в первом случае пересохранить
    /// файл, во втором перетащить его следующим. Один текст на обе причины сказал бы
    /// владельцу двух исправных `.csv`, что они не того формата.
    static func evaluateDrop(
        _ urls: [URL],
        supportedExtensions: [String] = supportedImportExtensions
    ) -> DropOutcome {
        var accepted: URL?
        var unsupported: [URL] = []
        var extra: [URL] = []

        for url in urls {
            guard isSupported(url, extensions: supportedExtensions) else {
                unsupported.append(url)
                continue
            }
            if accepted == nil {
                accepted = url
            } else {
                extra.append(url)
            }
        }

        let message = dropRejectionMessage(
            accepted: accepted,
            unsupported: unsupported,
            extra: extra,
            supportedExtensions: supportedExtensions
        )
        return DropOutcome(accepted: accepted, rejectionMessage: message)
    }

    /// Собирает текст отказа из двух возможных причин. `nil` — отказывать было не в чем.
    private static func dropRejectionMessage(
        accepted: URL?,
        unsupported: [URL],
        extra: [URL],
        supportedExtensions: [String]
    ) -> String? {
        var parts: [String] = []
        if !unsupported.isEmpty {
            parts.append(rejectionMessage(for: unsupported, supportedExtensions: supportedExtensions))
        }
        if !extra.isEmpty {
            parts.append(extraFilesMessage(for: extra))
        }
        guard parts.isEmpty else { return parts.joined(separator: " ") }

        // Пустая пачка — не успех: принимать нечего, а молчать нельзя (инвариант выше).
        return accepted == nil ? emptyDropMessage(supportedExtensions: supportedExtensions) : nil
    }

    /// Отказ подходящим по формату, но лишним файлам: причина в правиле «один файл за раз»,
    /// а не в их содержимом, и текст обязан это называть.
    static func extraFilesMessage(for extra: [URL]) -> String {
        let names = extra.map(\.lastPathComponent).joined(separator: ", ")
        let subject = extra.count == 1
            ? Localized.text("“\(names)” was skipped")
            : Localized.text("\(extra.count) files were skipped (\(names))")
        return Localized.text("\(subject): Kekoso imports one file at a time.")
    }

    /// Поддерживается ли расширение файла — регистронезависимо: Finder отдаёт расширение
    /// в исходном регистре имени, а `.CSV` и `.csv` один и тот же файл.
    static func isSupported(_ url: URL, extensions: [String] = supportedImportExtensions) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// Текст отказа (AC19): называет и отклонённые файлы поимённо, и форматы, которые раздел
    /// открывает, — «формат не поддерживается» без списка оставляет человека гадать, во что
    /// пересохранять свою таблицу.
    static func rejectionMessage(
        for rejected: [URL],
        supportedExtensions: [String] = supportedImportExtensions
    ) -> String {
        let formats = supportedExtensions.joined(separator: ", ")
        guard let first = rejected.first else { return "" }
        if rejected.count == 1 {
            return Localized.text("“\(first.lastPathComponent)” was not imported. Kekoso reads: \(formats).")
        }
        let names = rejected.map(\.lastPathComponent).joined(separator: ", ")
        return Localized.text("\(rejected.count) files were not imported (\(names)). Kekoso reads: \(formats).")
    }

    /// Отказ, когда принимать оказалось нечего вовсе.
    static func emptyDropMessage(supportedExtensions: [String] = supportedImportExtensions) -> String {
        Localized.text("Nothing to import. Drop a file Kekoso reads: \(supportedExtensions.joined(separator: ", ")).")
    }

    // MARK: - Тексты (R9a, R15, AC11)

    /// Текст пустого раздела. Пустой экран человек читает как поломку, поэтому объясняем,
    /// зачем словарь и как в нём появляются записи.
    static var emptyStateTitle: String { Localized.text("No words yet") }
    static var emptyStateExplanation: String {
        Localized.text("""
            Add a word Kekoso keeps misspelling — a name, a brand, a term — \
            and it will be written your way in every transcript. Import a list at any time.
            """)
    }

    // MARK: - Примеры для пустого состояния

    /// Готовый пример записи: что он показывает и что подставляет в поле ввода.
    ///
    /// Примеры — данные, а не вёрстка, по двум причинам. Первая: их обязан проверять тест —
    /// пример, который на самом деле ничего не заменит, учит неправильному прямо на первом
    /// экране, а заметить это глазами нельзя, потому что выглядит он ровно так же. Вторая:
    /// пример не только показывается, но и подставляется в поле по нажатию, то есть у него
    /// есть поведение, и хранить его половинками в двух местах нельзя.
    nonisolated struct Example: Identifiable, Equatable, Sendable {
        /// Название приёма — оно же заголовок карточки.
        let title: String
        /// Одна строка о том, когда этот приём нужен.
        let explanation: String
        let word: String
        /// Пустая означает термин (R9a) — тот же контракт, что у записи словаря.
        let replacement: String

        var id: String { word }
    }

    /// Два приёма словаря — ровно те, между которыми человек и путается.
    ///
    /// Их два, а не три и не пять: список примеров на пустом экране читают целиком или не
    /// читают вовсе, и третья карточка превратила бы объяснение в документацию. Слова взяты
    /// английские намеренно — весь интерфейс английский, и пример на другом языке читался бы
    /// как часть продукта, а не как образец.
    ///
    /// Сами слова нейтральны к продукту сознательно: первым примером замены стоял
    /// «super whisper → Superwhisper», и это было имя конкурирующей диктовки на первом же
    /// экране Kekoso. «git hub» ту же механику показывает не хуже — движок и правда разбивает
    /// такие имена надвое, — и никого при этом не рекламирует.
    static var examples: [Example] {
        [
            Example(
                title: Localized.text("Fix the spelling"),
                explanation: Localized.text("Kekoso hears the word already — you just want it written your way."),
                word: "OpenAI",
                replacement: ""
            ),
            Example(
                title: Localized.text("Replace a word"),
                explanation: Localized.text("Kekoso hears something else entirely — swap it for the right word."),
                word: "git hub",
                replacement: "GitHub"
            )
        ]
    }

    /// Подпись под полем ввода термина (R9a).
    ///
    /// Не украшение, а обязательство: человек, добавляющий термин, почти всегда ждёт, что
    /// слово «наконец начнёт распознаваться». В v1 этого нет — словарь правит написание и
    /// регистр уже верно услышанного слова, движка он не учит. Умолчать значит выдать
    /// ожидание, которое продукт не выполнит, а следом — разочарование и обращение в
    /// поддержку (Pitfall 17).
    static var termCaption: String {
        Localized.text("""
            Terms fix spelling and capitalisation of words Kekoso already heard correctly — \
            they don’t teach it new words.
            """)
    }

    /// Предупреждение под предпросмотром, когда запись ничего не меняет.
    ///
    /// Самая частая ловушка термина: слово, набранное строчными, сохранится и будет исправно
    /// заменять себя на себя. Предпросмотр это уже показывает — две одинаковые половины, — но
    /// одинаковость легко прочитать как «всё в порядке, так и должно быть». Фраза называет
    /// вещи своими именами и говорит, что сделать: правило про «что случилось, потом что
    /// делать» тут дороже краткости.
    static var previewChangesNothing: String {
        Localized.text("This changes nothing yet — type the word the way you want to see it written.")
    }

    /// Английские фразы об исходе ручного добавления (R15).
    private nonisolated enum Text {
        static func added(_ word: String) -> String { Localized.text("“\(word)” added.") }
        static func updated(_ word: String) -> String { Localized.text("“\(word)” updated.") }
        static func unchanged(_ word: String) -> String {
            Localized.text("“\(word)” is already in your vocabulary.")
        }
        static var rejected: String { Localized.text("Type a word first.") }
    }
}
