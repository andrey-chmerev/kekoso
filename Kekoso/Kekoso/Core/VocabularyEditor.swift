//
//  VocabularyEditor.swift
//  Kekoso
//

import Foundation

/// Итог `VocabularyEditing.add(word:replacement:)` — то же слияние, что применяет импорт
/// файла и раньше по кускам собирала вьюха: `VocabularyLogic.merge`. Отдельный псевдоним на
/// уровне протокола, а не прямая ссылка на `VocabularyLogic.MergeOutcome` в его сигнатуре, —
/// чтобы контракт `VocabularyEditing` не обязывал вызывающего знать, что слияние конкретно
/// живёт в `VocabularyLogic`.
typealias VocabularyMergeOutcome = VocabularyLogic.MergeOutcome

/// Общая склейка «прочитать словарь → слить одну запись (или удалить её) → записать на диск →
/// сообщить живой диктовке» — сегодня эту цепочку по кускам собирает `VocabularyView` (R13),
/// а требование R10 спецификации `mcp-server` («`vocabulary_add` добавляет правило через ту же
/// `VocabularyLogic.merge`, что и UI, и вызывает `reloadVocabulary()`, чтобы правило доехало
/// до живой диктовки») обязывает собрать её ровно так же во второй раз. Без общего типа так и
/// случится: второй вызывающий код рано или поздно забудет последний шаг — сигнал об
/// изменении, — и добавленное правило доедет до диктовки только после перезапуска (AC10).
///
/// `@MainActor`, а не `nonisolated`: обеим сторонам, которым протокол нужен уже сегодня и
/// понадобится завтра (`VocabularyView`, будущий обработчик `tools/call` MCP-сервера), нужен
/// главный поток — по умолчанию проекта (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`)
/// реализация вправе трогать состояние экрана напрямую внутри своего сигнала об изменении.
@MainActor
protocol VocabularyEditing {
    /// Добавляет или обновляет одну запись (R2, R10). Пустая `replacement` — термин (R9a).
    /// Слияние ищет совпадение по `matchKey`: повторное искомое в другом регистре обновляет
    /// существующую запись, а не заводит вторую (AC13) — то же правило, что у импорта файла.
    func add(word: String, replacement: String) throws -> VocabularyMergeOutcome

    /// Удаляет запись с этим искомым, если она есть. Отсутствие — не ошибка: результат
    /// совпадает с тем, что уже было, и переписывать диск ради этого незачем.
    func remove(word: String) throws

    /// Текущий словарь, схлопнутый по `matchKey` (REV-5) — то же правило, что применяет
    /// `VocabularyLogic.compile`, иначе список назвал бы «настоящей» не ту запись, которую
    /// применяет диктовка.
    func list() throws -> [VocabularyEntry]
}

/// Единственная реализация `VocabularyEditing`: хранилище на диске плюс сигнал живой
/// диктовке о том, что словарь изменился.
///
/// Хранилище — `VocabularyStoring?`, а не обязательный параметр, ровно по причине, которая
/// уже разобрана в `VocabularyStoreBinding.swift`: `Application Support` бывает недоступен, и
/// это не повод писать второй тип на случай отсутствия хранилища — `nil` даёт тот же честный
/// бросок `VocabularyStoreError.baseDirectoryUnavailable`, что раньше бросала вьюха сама
/// внутри своего замыкания `save`.
///
/// `nonisolated`, как и сам `VocabularyStore` (см. его doc-комментарий): протокол
/// `VocabularyEditing` помечен `@MainActor` ради вызывающих, которым нужен главный поток
/// (`VocabularyView`), но нонизолированная реализация ровно так же удовлетворяет
/// изолированному требованию протокола (её можно вызвать синхронно из любого актора) и вдобавок
/// не тянет за собой изоляцию в конструктор — без неё выражение по умолчанию
/// `VocabularyView.init(editor:)` не собиралось: генератор аргумента по умолчанию не наследует
/// изоляцию инициализатора `View`, и `MainActor`-инициализатор оказывался недостижим из
/// нонизолированного контекста превью.
nonisolated struct VocabularyEditor: VocabularyEditing {
    private let store: VocabularyStoring?
    private let onVocabularyChanged: () -> Void

    init(store: VocabularyStoring?, onVocabularyChanged: @escaping () -> Void) {
        self.store = store
        self.onVocabularyChanged = onVocabularyChanged
    }

    func add(word: String, replacement: String) throws -> VocabularyMergeOutcome {
        let store = try requireStore()
        let existing = try currentEntries(from: store)
        let row = VocabularyLogic.ParsedRow(line: 1, word: word, replacement: replacement)
        let outcome = VocabularyLogic.merge(existing: existing, imported: [row], source: .manual)

        // Пустое по существу искомое (одни пробелы после нормализации) не сливается ни во что —
        // `merge` возвращает его в `skipped`, а не как «updated/unchanged». Писать в этом случае
        // нечего: `outcome.entries` совпадает с `existing`, и переписывать диск и звать сигнал
        // ради строки, которая не изменила ни единой записи, незачем (та же логика, что раньше
        // была в `VocabularyView.addManually`, ветка `.rejected`).
        if outcome.skipped.isEmpty {
            try persist(outcome.entries, to: store)
        }
        return outcome
    }

    func remove(word: String) throws {
        let store = try requireStore()
        let existing = try currentEntries(from: store)
        let key = VocabularyEntry.matchKey(for: word)
        let remaining = existing.filter { $0.matchKey != key }

        // Не найдено — не ошибка, но и писать на диск незачем: список уже ровно тот, что
        // просят оставить, а лишняя запись без изменений дала бы диктовке лишний повод
        // перечитать то, что на самом деле не менялось.
        guard remaining.count != existing.count else { return }
        try persist(remaining, to: store)
    }

    func list() throws -> [VocabularyEntry] {
        try currentEntries(from: try requireStore())
    }

    private func requireStore() throws -> VocabularyStoring {
        guard let store else { throw VocabularyStoreError.baseDirectoryUnavailable }
        return store
    }

    /// Дубли по `matchKey` схлопываются на пути чтения — то же правило, что применяют
    /// `AppEnvironment.vocabularyEntries(from:)` и `VocabularyView.loadCollapsing(from:)`
    /// (REV-5): без него слияние здесь и то, что применяет диктовка, разошлись бы в том,
    /// какая из двух записей с одинаковым ключом настоящая.
    private func currentEntries(from store: VocabularyStoring) throws -> [VocabularyEntry] {
        VocabularyLogic.collapsingDuplicates(try store.load().entries)
    }

    private func persist(_ entries: [VocabularyEntry], to store: VocabularyStoring) throws {
        try store.replaceAll(entries)
        onVocabularyChanged()
    }
}
