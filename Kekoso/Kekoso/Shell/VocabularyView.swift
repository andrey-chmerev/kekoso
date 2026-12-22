//
//  VocabularyView.swift
//  Kekoso
//

import SwiftUI

/// Раздел `Vocabulary` (R9a, R12, R13, R14, R15): одно поле ввода сверху, список записей под
/// ним и панель импорта в самом низу.
///
/// Экран не решает ничего сам. Что означает нажатие в поле — `VocabularyViewLogic.submitIntent`,
/// чем кончилось ручное добавление — `VocabularyViewLogic.addEntry`, что стало со словарём
/// после файла — `VocabularyLogic.merge`. Слияние импорта раздел зовёт сам (`applyImport`),
/// но правило внутри чужое, общее с ручным добавлением. Здесь остаётся ровно четыре
/// обязанности: показать, слить разобранный файл с нынешним списком, записать на диск и
/// сказать вслух, чем это кончилось. Правило
/// уникальности искомого (R2, AC13), продублированное во вьюхе условием внутри `.onSubmit`,
/// однажды разошлось бы с тем же правилом на импорте — и «openai» поверх «OpenAI» давало бы
/// разный результат в зависимости от способа ввода.
///
/// Хранилище инжектируется замыканиями `load`/`save`, а не берётся прямо из `VocabularyStore()`
/// (тот же приём, что у `HistoryView`): превью и тесты обязаны работать без файла в
/// `Application Support`, а состояние «словарь не читается» — воспроизводиться броском из
/// замыкания, а не порчей настоящего файла человека.
struct VocabularyView: View {
    /// Чтение словаря. Именно `throws`, а не «пустой массив на любую беду»: `VocabularyStore`
    /// бросает `fileCorrupted` намеренно, и экран обязан этот бросок увидеть (см. `reload()`).
    /// И именно `VocabularyLoad`, а не голый массив: вторая беда — «часть записей не
    /// прочиталась» — броском не сигнализируется (остальные читаются, R29), а массив о ней
    /// сказать не мог. Экран — единственное место, где эта новость кому-то нужна.
    private let load: () throws -> VocabularyLoad

    /// Запись словаря целиком. Тоже `throws`: отказ диска — новость для человека, а не повод
    /// показать список, которого на диске нет.
    private let save: ([VocabularyEntry]) throws -> Void

    /// Сигнал «словарь изменился» — уходит после **каждой** успешной записи: добавления,
    /// правки, удаления, импорта. Через него живая диктовка пересобирает свой снимок словаря
    /// (`AppEnvironment.reloadVocabulary()`); без него человек после импорта продолжал бы
    /// диктовать по словарю, собранному при запуске, и не догадывался бы об этом.
    private let onVocabularyChanged: () -> Void

    /// Склейка «слить одну запись/удалить её → записать → сообщить» из `Core/VocabularyEditor.swift`
    /// (Task 21, R10) — общая с будущим MCP-инструментом `vocabulary_add`/`vocabulary_remove`.
    /// Гейт на нечитаемый файл и на непрочитанные записи (`canPersistChanges()`) сервис не
    /// знает — это состояние экрана. Правку на месте, импорт и переименование при слиянии
    /// (`commitEditing`) сервис не покрывает — это произвольный массив, а не одна запись, и
    /// те пути идут через `save`, как раньше.
    private let editor: any VocabularyEditing

    @State private var entries: [VocabularyEntry] = []

    /// Словарь не читается — состояние, в котором запись запрещена целиком (см. `reload()`).
    @State private var loadFailure: String?

    /// Последняя неудачная запись на диск. Отдельно от `loadFailure`: «не смогли прочитать»
    /// гасит весь раздел, «не смогли сохранить» — разовая беда поверх работающего раздела.
    @State private var writeFailure: String?

    /// Сколько записей потерялось при последнем чтении (R29). Ноль — обычное состояние.
    @State private var skippedCount = 0

    /// Сколько записей схлопнулось повторами по ключу при последнем чтении (REV-5). Отдельно
    /// от `skippedCount`: беды разной тяжести и с разными последствиями для записи на диск —
    /// разобрано в `VocabularyLoad.collapsedCount` и `VocabularyLossLogic.allowsWriting`.
    @State private var collapsedCount = 0

    /// Человек увидел плашку о потере и согласился писать словарь без потерянных записей.
    ///
    /// Отдельный флаг, а не просто показанная плашка, потому что показать мало: потерю
    /// закрепляет первый же `replaceAll`, и не читавший плашку узнал бы о ней, когда спасать
    /// уже нечего. Поэтому до подтверждения запись не идёт. Раздел при этом работает целиком
    /// (в отличие от `loadFailure`): цена — одно нажатие в редком случае против потери навсегда.
    @State private var isLossAcknowledged = false

    /// Чем кончилась последняя ручная операция — фраза из `VocabularyViewLogic` (R15).
    @State private var message: String?

    @State private var input = ""

    /// Искомое, для которого поле сейчас спрашивает замену (⌘⏎, R12). `nil` — обычный режим.
    @State private var pendingWord: String?

    @State private var editing: Editing?
    @State private var pendingDeletion: VocabularyEntry?
    @FocusState private var isInputFocused: Bool

    /// Запись, открытая на правку. Копия полей, а не `VocabularyEntry`: пока человек печатает,
    /// в словаре обязана лежать прежняя версия — иначе отменённая правка уже стёрла бы старое
    /// значение, а незаконченное искомое участвовало бы в замене на живой диктовке.
    private struct Editing: Equatable {
        let id: UUID
        var word: String
        var replacement: String
    }

    /// Рабочий инициализатор приложения: хранилище целиком. `nil` (например, недоступный
    /// `Application Support`) не превращается в пустой словарь — он превращается в честный
    /// бросок и видимое состояние «писать некуда».
    /// Инициализатор для превью и тестов: обе половины работы с диском — замыканиями.
    init(
        load: @escaping () throws -> VocabularyLoad,
        save: @escaping ([VocabularyEntry]) throws -> Void,
        editor: any VocabularyEditing = VocabularyEditor(store: nil, onVocabularyChanged: {}),
        onVocabularyChanged: @escaping () -> Void = {}
    ) {
        self.load = load
        self.save = save
        self.editor = editor
        self.onVocabularyChanged = onVocabularyChanged
        // Первое чтение — здесь, а не в `.task`: тот выполняется после первого кадра, и раздел
        // успевал мигнуть пустым состоянием («словарь пуст, добавьте первое слово») человеку,
        // у которого словарь полон. Пустой словарь — это утверждение о диске, а не заглушка,
        // и делать его до чтения диска нельзя.
        let initial = Self.loaded(by: load)
        _entries = State(initialValue: initial.entries)
        _skippedCount = State(initialValue: initial.skippedCount)
        _collapsedCount = State(initialValue: initial.collapsedCount)
        _loadFailure = State(initialValue: initial.loadFailure)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Vocabulary")
                    .font(.system(size: 26, weight: .bold))

                if let loadFailure {
                    VocabularyUnreadableNotice(message: loadFailure) { reload() }
                } else {
                    VocabularyFileNotices(
                        skippedCount: skippedCount,
                        collapsedCount: collapsedCount,
                        isLossAcknowledged: isLossAcknowledged,
                        onReload: { reload() },
                        onAcknowledgeLoss: { isLossAcknowledged = true }
                    )
                    inputSection
                    entriesSection
                    importSection
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert(
            "Delete this word?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { entry in
            Button("Delete", role: .destructive) { delete(entry) }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { entry in
            Text(VocabularyDiskMessages.deletionWarning(for: entry))
        }
    }

    // MARK: - Поле ввода (R12, R9a, AC12)

    private var inputSection: some View {
        VocabularyInputField(
            input: $input,
            pendingWord: pendingWord,
            message: message,
            writeFailure: writeFailure,
            isInputFocused: $isInputFocused,
            onSubmit: { isCommandPressed in submit(isCommandPressed: isCommandPressed) },
            onCancelReplacement: { cancelReplacement() }
        )
    }

    // MARK: - Список записей (R13, R14)

    @ViewBuilder
    private var entriesSection: some View {
        if entries.isEmpty {
            emptyState
        } else {
            LazyVStack(alignment: .leading, spacing: 12) {
                // Заголовок колонок стоит внутри списка, а не над всем разделом: он объясняет
                // именно эти строки и обязан исчезнуть вместе с ними на пустом словаре, где
                // объяснять ещё нечего.
                VocabularyColumnHeader()

                ForEach(displayedEntries) { entry in
                    row(entry)
                }
            }
        }
    }

    /// Порядок показа обратен порядку хранения: только что добавленное слово обязано оказаться
    /// сразу под полем ввода, иначе на словаре в сотню записей человек не увидит результата
    /// своего ⏎ (AC12). На диск при этом уходит `entries` как есть — слияние держит обновлённую
    /// запись на её прежнем месте (`VocabularyLogic.merge`), и пересортировка перед записью
    /// сломала бы это обещание.
    private var displayedEntries: [VocabularyEntry] { entries.reversed() }

    private var emptyState: some View {
        VocabularyEmptyState { tryExample($0) }
    }

    /// Кладёт пример в поле ввода — ровно в то состояние, в котором человек оказался бы, набрав
    /// его сам. Запись при этом не создаётся: нажатие «Add» остаётся за человеком, иначе первый
    /// экран оставлял бы в чужом словаре свой пример.
    ///
    /// Пара приходит в поле уже в режиме замены (`pendingWord`), а не двумя действиями подряд:
    /// показать ⌘⏎ и заставить его повторить — разные вещи, а увидеть заполненные обе половины
    /// сразу здесь важнее, чем отработать сочетание.
    private func tryExample(_ example: VocabularyViewLogic.Example) {
        pendingWord = example.replacement.isEmpty ? nil : example.word
        input = example.replacement.isEmpty ? example.word : example.replacement
        message = nil
        isInputFocused = true
    }

    private func row(_ entry: VocabularyEntry) -> some View {
        VocabularyEntryRow(
            entry: entry,
            isEditing: editing?.id == entry.id,
            draftWord: editingWord,
            draftReplacement: editingReplacement,
            onEdit: { beginEditing(entry) },
            onDelete: { pendingDeletion = entry },
            onSave: { commitEditing() },
            onCancel: { editing = nil }
        )
    }

    private var editingWord: Binding<String> {
        Binding(get: { editing?.word ?? "" }, set: { editing?.word = $0 })
    }

    private var editingReplacement: Binding<String> {
        Binding(get: { editing?.replacement ?? "" }, set: { editing?.replacement = $0 })
    }

    // MARK: - Импорт (R16, R25)

    /// Панель импорта встроена **вне** списка и никогда внутри `List`: `.dropDestination`
    /// внутри `List` не срабатывает (research.md Pitfall 10) — поэтому список здесь `ScrollView`
    /// с `ForEach`, как в `HistoryView`, а не `List`.
    ///
    /// Отчёт об импорте печатает сама панель, поэтому раздел своей фразы не добавляет: две
    /// разные формулировки об одном действии заставили бы человека решать, какой из них верить.
    /// Раздел делает то, чего панель делать не вправе, — сливает файл с нынешним словарём,
    /// пишет результат на диск и рассылает сигнал.
    private var importSection: some View {
        VocabularyImportPanel { parsed in applyImport(parsed) }
    }

    /// Сливает разобранный файл с **текущим** словарём и записывает результат.
    ///
    /// Слияние делает раздел, а не панель импорта, и это не вкусовщина. Разбор файла у предела
    /// в 4 МБ идёт секунды, и всё это время список живёт своей жизнью: человек успевает добавить
    /// слово, удалить другое, перетащить второй файл. Панель, которой словарь передали параметром,
    /// слила бы файл со снимком, снятым в момент старта задачи, и уложила бы его на диск поверх
    /// всего, что человек сделал в промежутке. Здесь взять устаревший снимок неоткуда: `entries`
    /// читается ровно в тот момент, когда словарь и записывается.
    ///
    /// - Returns: отчёт для панели (R25) или `nil`, если записать не удалось. Сказать «3 записи
    ///   добавлены» о словаре, который не лёг на диск, значит соврать; причина отказа к этому
    ///   моменту уже названа под полем ввода (`writeFailure`).
    private func applyImport(_ parsed: VocabularyImportPanel.ParsedFile) -> String? {
        let outcome = VocabularyLogic.merge(existing: entries, imported: parsed.rows, skipped: parsed.skipped)
        guard persist(outcome.entries, message: nil) else { return nil }
        return VocabularyLogic.report(for: outcome)
    }

    // MARK: - Действия

    /// Читает словарь при появлении раздела.
    ///
    /// «Пусто» и «не прочитали» здесь намеренно два разных состояния, а не один пустой список.
    /// `VocabularyStore.load()` бросает `fileCorrupted` ровно ради этого: показать пустой список
    /// поверх нечитаемого файла значило бы позвать человека добавить слово — и первым же
    /// `replaceAll` затереть то, что ещё можно было спасти руками (Pitfall 15). Поэтому в этом
    /// состоянии запись заблокирована целиком, а файл остаётся нетронутым.
    private func reload() {
        let loaded = Self.loaded(by: load)
        entries = loaded.entries
        skippedCount = loaded.skippedCount
        collapsedCount = loaded.collapsedCount
        loadFailure = loaded.loadFailure
        // Согласие сбрасывается на каждое чтение намеренно: файл мог быть починен редактором
        // между двумя чтениями (кнопка «Reload File» ровно для этого) — тогда подтверждать
        // нечего; а если потеря осталась, согласие на неё даётся заново, а не щелчком из прошлого.
        isLossAcknowledged = false
    }

    /// Отправка поля ввода: решение принимает `VocabularyViewLogic.submitIntent`, здесь только
    /// различается, был ли зажат ⌘.
    private func submit(isCommandPressed: Bool) {
        if let pendingWord {
            // Поле уже спрашивает замену для выбранного искомого: модификатор здесь ничего не
            // меняет, а пустая замена законна — она означает «пусть остаётся термином».
            addManually(word: pendingWord, replacement: input)
            return
        }

        switch VocabularyViewLogic.submitIntent(for: input, isCommandPressed: isCommandPressed) {
        case let .addTerm(word):
            addManually(word: word, replacement: "")
        case let .editReplacement(word):
            // ⌘⏎ ничего не сохраняет: записи ещё нет, поле переходит ко второй половине пары
            // (R12, AC12). Слово запоминается нормализованным — таким оно и уйдёт в словарь.
            pendingWord = word
            input = ""
            message = nil
            isInputFocused = true
        case .ignore:
            // Человек ничего не ввёл: записи не было, и отказывать не в чем — поле как было.
            break
        }
    }

    /// Ручное добавление — через `VocabularyEditing.add(word:replacement:)` (Task 21, R10):
    /// та же склейка «слить → записать → сообщить», что нужна MCP-инструменту `vocabulary_add`.
    /// Классификация исхода и тексты остаются в `VocabularyViewLogic.manualEntryOutcome`,
    /// только уже поверх готового `VocabularyMergeOutcome` — сервис слил ровно один раз, второй
    /// раз слиянию здесь взяться неоткуда.
    private func addManually(word: String, replacement: String) {
        guard canPersistChanges() else { return }

        do {
            let outcome = try editor.add(word: word, replacement: replacement)
            let classified = VocabularyViewLogic.manualEntryOutcome(from: outcome, word: word)
            guard classified.change != .rejected else {
                // Отказ — тоже новость: поле не очищается, чтобы набранное не пропало с ним.
                message = classified.message
                writeFailure = nil
                return
            }
            applyPersistedState(classified.entries, message: classified.message)

            // Поле очищается только после успешной записи: иначе диск отказал бы, а слово исчезло.
            input = ""
            pendingWord = nil
            isInputFocused = true
        } catch {
            writeFailure = VocabularyDiskMessages.writeFailureMessage(for: error)
        }
    }

    private func beginEditing(_ entry: VocabularyEntry) {
        message = nil
        writeFailure = nil
        editing = Editing(id: entry.id, word: entry.word, replacement: entry.replacement)
    }

    /// Сохраняет правку записи.
    ///
    /// Веток две, и различают они судьбу самой записи, а не правило уникальности — правило
    /// одно и живёт в `VocabularyViewLogic.addEntry`:
    /// - искомое по сути не изменилось (тот же `matchKey`) — запись правится на месте, сохраняя
    ///   `id`, `createdAt` и своё положение: смена одной только замены это правка, и она не
    ///   имеет права называться «added» и уезжать в конец словаря;
    /// - искомое изменилось — правка идёт тем же слиянием, что и ручное добавление, иначе
    ///   переименование «openai» рядом с уже существующей «OpenAI» завело бы дубликат в обход R2.
    private func commitEditing() {
        guard let editing, let index = entries.firstIndex(where: { $0.id == editing.id }) else { return }
        let entry = entries[index]

        if VocabularyEntry.matchKey(for: editing.word) == entry.matchKey {
            var updated = entries
            updated[index] = VocabularyEntry(
                id: entry.id,
                word: VocabularyEntry.normalizedText(editing.word),
                replacement: VocabularyEntry.normalizedText(editing.replacement),
                createdAt: entry.createdAt,
                source: entry.source
            )
            if persist(updated, message: "“\(updated[index].word)” updated.") {
                self.editing = nil
            }
            return
        }

        let outcome = VocabularyViewLogic.addEntry(
            word: editing.word,
            replacement: editing.replacement,
            to: entries.filter { $0.id != entry.id }
        )
        guard outcome.change != .rejected else {
            // Ни одной записи не потеряно: словарь остался прежним (правленую запись из него
            // вынимает только `outcome.entries`, а его мы не берём), редактор открыт, причина
            // названа вслух.
            message = outcome.message
            writeFailure = nil
            return
        }
        if persist(outcome.entries, message: outcome.message) {
            self.editing = nil
        }
    }

    /// Удаление — через `VocabularyEditing.remove(word:)` (Task 21, R10), общая с MCP-инструментом
    /// `vocabulary_remove`.
    private func delete(_ entry: VocabularyEntry) {
        pendingDeletion = nil
        guard canPersistChanges() else { return }

        do {
            try editor.remove(word: entry.word)
        } catch {
            writeFailure = VocabularyDiskMessages.writeFailureMessage(for: error)
            return
        }
        applyPersistedState(entries.filter { $0.id != entry.id }, message: "“\(entry.word)” deleted.")
    }

    private func cancelReplacement() {
        // Слово возвращается в поле, а не пропадает: человек нажал ⌘⏎ и передумал, а не отменил
        // ввод — заставлять его набирать то же слово заново незачем.
        input = pendingWord ?? input
        pendingWord = nil
        isInputFocused = true
    }

    /// Единственная точка записи словаря на диск — и единственное место, откуда уходит
    /// `onVocabularyChanged`.
    ///
    /// Одна точка ради одного обещания: после любой правки (добавление, правка, удаление,
    /// импорт) живая диктовка обязана работать по новому словарю, а не по снимку, собранному
    /// при запуске. Разнеси запись по четырём обработчикам — и однажды один из них забудет
    /// позвать сигнал; человек будет диктовать в старый словарь и не узнает об этом.
    ///
    /// Список в памяти меняется **после** успешной записи: если диск отказал, экран обязан
    /// показывать то, что действительно лежит в файле, а не то, что человек надеялся сохранить.
    @discardableResult
    private func persist(_ updated: [VocabularyEntry], message: String?) -> Bool {
        guard canPersistChanges() else { return false }

        do {
            try save(updated)
        } catch {
            writeFailure = VocabularyDiskMessages.writeFailureMessage(for: error)
            return false
        }

        applyPersistedState(updated, message: message)
        onVocabularyChanged()
        return true
    }

    /// Гейт перед любой записью — то же, что раньше стояло в начале `persist(_:message:)`,
    /// вынесено отдельно ради `addManually`/`delete`: они пишут через `VocabularyEditing`,
    /// который про эти две беды экрана (нечитаемый файл, непрочитанные записи без согласия)
    /// не знает — это состояние `VocabularyView`, а не свойство словаря.
    private func canPersistChanges() -> Bool {
        guard loadFailure == nil else {
            // Сюда попасть можно только мимо интерфейса (поля и панели импорта в этом состоянии
            // нет), но молчать всё равно нельзя: запись не состоялась.
            writeFailure = VocabularyDiskMessages.writeBlocked
            return false
        }

        guard VocabularyLossLogic.allowsWriting(
            skippedCount: skippedCount,
            collapsedCount: collapsedCount,
            isAcknowledged: isLossAcknowledged
        ) else {
            // Часть записей не прочиталась, и человек ещё не сказал, что согласен их лишиться.
            // Первый же `replaceAll` уложил бы урезанный словарь поверх файла и закрыл вопрос
            // навсегда — а испорченную запись до этого момента ещё можно вытащить редактором.
            // Поэтому запись ждёт: плашка на экране, оба выхода из положения названы вслух.
            writeFailure = VocabularyLossMessages.writeBlocked
            return false
        }

        return true
    }

    /// Приводит состояние экрана в соответствие с тем, что теперь на диске — общая часть
    /// `persist(_:message:)` и операций через `VocabularyEditing`, у которых запись уже
    /// состоялась к моменту вызова.
    private func applyPersistedState(_ updated: [VocabularyEntry], message: String?) {
        entries = updated
        // Файл теперь содержит ровно то, что в памяти: непрочитанных записей в нём больше нет
        // (человек согласился их лишиться), повторов по ключу — тоже. Плашки описывают файл,
        // и оставить их значило бы утверждать про него то, чего в нём уже нет, — начиная с
        // «файл цел, записи ещё можно спасти редактором».
        skippedCount = 0
        collapsedCount = 0
        isLossAcknowledged = false
        writeFailure = nil
        self.message = message
    }
}
