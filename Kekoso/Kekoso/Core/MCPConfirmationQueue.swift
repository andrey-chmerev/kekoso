//
//  MCPConfirmationQueue.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Хранилище заявок на подтверждение разрушительных MCP-инструментов (`vocabulary_remove`,
/// `model_remove`) поверх чистой машины состояний `MCPConfirmationLogic` (R11, AC7, AC8, AC9).
///
/// Это единственное место во всём MCP-контуре, где вызываются `VocabularyEditing.remove(word:)`
/// и `ModelStore.remove(_:)` — см. doc-комментарий `MCPDestructiveTools` про то, почему это
/// решено именно так, а не проверкой внутри обработчика инструмента.
///
/// `@MainActor`, как и `MCPCallJournal` (второй тип с состоянием сессии MCP): второго писателя
/// у очереди по конструкции не бывает — обработчик вызовов и будущий экран подтверждений оба
/// живут на главном потоке, отдельный лок был бы вторым источником правды о том, кто сейчас
/// пишет, без единой причины иметь его.
@MainActor
final class MCPConfirmationQueue {
    /// Заявка, ещё ожидающая решения человека — то немногое, что нужно будущему экрану
    /// подтверждений (см. задачу: показ в интерфейсе делает отдельная задача, этот тип отдаёт
    /// только список, а не вьюху).
    struct PendingConfirmation: Sendable, Identifiable, Equatable {
        let id: UUID
        let summary: String
    }

    /// Разрушительное действие, которое выполнится, если и только если человек подтвердит
    /// заявку — хранится вместе с заявкой, а не воссоздаётся из слова/идентификатора заново
    /// в момент подтверждения: то, что видел человек в `summary`, обязано быть тем же самым
    /// действием, которое затем выполнится, а не повторным чтением состояния, успевшего
    /// измениться между подачей заявки и нажатием кнопки.
    private enum Action {
        case removeVocabularyWords([String])
        case removeModel(ModelDescriptor)
        case forgetVoice(UUID, valid: () -> Bool, remove: () throws -> Void)
        case removeProfile(UUID, valid: () -> Bool, remove: () -> Void)
    }

    /// Логическая цель заявки — то, чем один и тот же запрос агента опознаётся как один и тот
    /// же запрос при повторном вызове (REV-2), а не только по `UUID` заявки: у агента попросту
    /// нет способа узнать `id` заранее — схемы `vocabulary_remove` (`{word}`) и `model_remove`
    /// (`{identifier}`) не несут поля `id`, и единственный доступный агенту способ «переспросить
    /// статус» — вызвать тот же инструмент с теми же аргументами ещё раз.
    ///
    /// `word` нормализуется через `VocabularyEntry.matchKey(for:)` — то же сравнение
    /// регистронезависимо и с нормализацией пробелов, что и у самого словаря (R2), иначе
    /// `"Kekoso"` и `"kekoso"` заводили бы две разные заявки на одно и то же правило.
    private enum Target: Hashable {
        case vocabularyWords([String])
        case model(String)
        case voice(UUID)
        case profile(UUID)
    }

    private struct Entry {
        var request: MCPConfirmationLogic.Request
        let summary: String
        let action: Action
    }

    /// Окно, в течение которого заявка ждёт ответа человека, прежде чем `status(of:)` начнёт
    /// отвечать `expired` (AC9). Пять минут — жест, в открытом окне Kekoso это заведомо
    /// достаточно, а незамеченная заявка не должна висеть исполнимой намного дольше того,
    /// сколько агент реально готов ждать одного вызова инструмента.
    ///
    /// `nonisolated`: значения параметров по умолчанию (см. `init` ниже, `ttl:`) вычисляются
    /// вне изоляции объявления, в котором стоят — без этой пометки главный поток был бы обязателен уже для
    /// вычисления дефолта, хотя сам дефолт — неизменяемая константа, которую с тем же успехом
    /// может прочитать любой поток (REV-18).
    nonisolated static let defaultTTL: TimeInterval = 5 * 60

    private let vocabulary: VocabularyEditing
    private let modelStore: ModelStore
    private let ttl: TimeInterval
    private let now: () -> Date

    /// Пути, разрешённые вручную (R15, AC6) — общий с потребителями снаружи (`MCPTranscriptionTools`
    /// читает `isAllowed(path:)`, объединяя его с `AppPreferences.mcpAllowedDirectories`, до этого
    /// же типа `perform(_:)` ниже дописывает подтверждённый путь). Не `private`: третий вид заявки
    /// этой очереди только кладёт заявку и исполняет подтверждение, а знание о том, что уже
    /// разрешено, нужно и вызывающему инструменту — заводить для этого второй, дублирующий список
    /// внутри `MCPTranscriptionTools` означало бы два источника правды об одном и том же наборе
    /// путей.

    private var entries: [UUID: Entry] = [:]

    /// `now` — замыкание, а не чтение системных часов напрямую (тот же приём, что и в
    /// `MCPToolService`): тест управляет временем подставным замыканием и проверяет границу TTL
    /// без `sleep` и без гонки между временем теста и временем машины.
    init(
        vocabulary: VocabularyEditing,
        modelStore: ModelStore,
        ttl: TimeInterval = MCPConfirmationQueue.defaultTTL,
        now: @escaping () -> Date = Date.init
    ) {
        self.vocabulary = vocabulary
        self.modelStore = modelStore
        self.ttl = ttl
        self.now = now
    }

    /// Заявки, всё ещё ожидающие решения человека — не «все когда-либо поданные», а именно те,
    /// у которых `status(of:)` прямо сейчас `.pending`: истёкшая или уже решённая заявка не
    /// должна маячить в списке, который читает экран подтверждений, как будто с ней ещё нужно
    /// что-то сделать.
    var pendingConfirmations: [PendingConfirmation] {
        entries.compactMap { id, entry in
            status(of: id) == .pending ? PendingConfirmation(id: id, summary: entry.summary) : nil
        }
    }

    /// Число заявок, ещё занимающих память хранилища прямо сейчас — вне зависимости от статуса.
    /// Не читается никаким производственным кодом (ни экраном подтверждений, ни `MCPDestructiveTools`
    /// — им обоим достаточно `pendingConfirmations`/`status(of:)`): единственный потребитель —
    /// тест на то, что рост `entries` ограничен (REV-9), которому иначе неоткуда взять число,
    /// не трогая приватное хранилище напрямую.
    var trackedEntryCount: Int { entries.count }

    // MARK: - Подача заявки (зовёт только `MCPDestructiveTools`)

    /// Кладёт заявку на удаление правила словаря и возвращает готовый ответ агенту — правило
    /// **не удаляется** этим вызовом (AC7): `summary` называет ровно то правило, которое
    /// предстоит удалить (искомое и его текущую замену, если оно вообще существует), чтобы
    /// человек в окне Kekoso подтверждал по существу, а не по голому слову.
    ///
    /// Повторный вызов с тем же (регистронезависимо) словом не заводит вторую заявку (REV-2):
    /// пока первая ещё `pending`, возвращается её же `id` и её же `summary`; как только человек
    /// решил или заявка истекла, возвращается тот же `id` вместе с явным текстом статуса —
    /// это и есть единственный способ для агента узнать исход, раз у `vocabulary_remove` нет
    /// поля `id` в схеме, чтобы опросить статус напрямую.
    /// Пачка целиком — одна заявка и одно решение человека: подтверждать десять правил
    /// десятью нажатиями значит превращать защиту в помеху, после которой человек перестаёт
    /// читать, что именно подтверждает. Дедупликация идёт по **множеству** слов: тот же набор
    /// возвращает ту же заявку, набор с добавленным или убранным словом — уже другая заявка,
    /// потому что человек согласился ровно на тот список, который прочитал.
    func submitVocabularyRemoval(words: [String]) -> (id: UUID, summary: String) {
        let matchKeys = Set(words.map(VocabularyEntry.matchKey(for:))).sorted()
        return submit(
            target: .vocabularyWords(matchKeys),
            action: .removeVocabularyWords(words),
            freshSummary: { self.vocabularyRemovalSummary(for: words) }
        )
    }

    /// Кладёт заявку на удаление модели и возвращает готовый ответ агенту — модель **не
    /// удаляется** этим вызовом (AC8): `summary` называет модель и сколько места освободится,
    /// посчитанное по `ModelDescriptor.approximateTotalSizeBytes` (та же оценка, которой каталог
    /// уже пользуется для проверки свободного места перед загрузкой, см. `ModelStorage.ensureFreeSpace`).
    ///
    /// Дедуплицируется по идентификатору модели — та же причина и то же поведение, что у
    /// `submitVocabularyRemoval` (REV-2).
    func submitProfileRemoval(
        _ profile: DictationMode, valid: @escaping () -> Bool, remove: @escaping () -> Void
    ) -> (id: UUID, summary: String) {
        submit(
            target: .profile(profile.id),
            action: .removeProfile(profile.id, valid: valid, remove: remove),
            freshSummary: { Localized.text("Remove dictation profile “\(profile.name)” and its assignments?") }
        )
    }

    func submitVoiceRemoval(
        id: UUID, name: String, valid: @escaping () -> Bool, remove: @escaping () throws -> Void
    ) -> (id: UUID, summary: String) {
        submit(
            target: .voice(id), action: .forgetVoice(id, valid: valid, remove: remove),
            freshSummary: { Localized.text("Forget the voice of \(name)? Past transcripts will keep the name.") }
        )
    }

    func submitModelRemoval(_ model: ModelDescriptor) -> (id: UUID, summary: String) {
        submit(
            target: .model(model.identifier),
            action: .removeModel(model),
            freshSummary: { self.modelRemovalSummary(for: model) }
        )
    }

    // MARK: - Опрос статуса

    /// Статус заявки на текущий момент (`now()`) — первый и сотый опрос неотличимого по коду
    /// вызова, но не по ответу: до дедлайна оба раза `.pending`, после — оба раза `.expired`,
    /// и переход между ними происходит ровно один раз, в момент дедлайна (AC9). Опрос по
    /// незнакомому `id` — `.unknown`, а не `.pending` (см. doc-комментарий `MCPConfirmationLogic`).
    func status(of id: UUID) -> MCPConfirmationLogic.Status {
        MCPConfirmationLogic.status(of: entries[id]?.request, now: now())
    }

    /// Готовый текст для агента на текущий статус заявки — прямой проброс в `MCPConfirmationLogic.message`,
    /// чтобы у обработчика инструмента не было второго места, откуда брать формулировку.
    func message(for id: UUID) -> String {
        MCPConfirmationLogic.message(for: status(of: id))
    }

    // MARK: - Решение человека

    /// Человек нажал «подтвердить» в окне Kekoso. Это единственный путь в этом типе (и во всём
    /// MCP-контуре), которым разрушительное действие вообще может произойти — сюда не передают
    /// ни слово, ни модель, ни замыкание: единственный аргумент — `id` уже поданной заявки,
    /// а какое действие она несёт, помнит сама заявка (см. `Action` выше).
    ///
    /// Заявка, которая уже не `.pending` (решена, истекла или не существует), — не ошибка
    /// вызывающего, а тихий no-op: повторное нажатие «подтвердить» (двойной клик, гонка UI)
    /// не должно попытаться удалить дважды то, что уже удалено первым нажатием, — как только
    /// решение принято, `status(of:)` перестаёт быть `.pending`, и второй вызов сюда не проходит
    /// дальше guard'а.
    ///
    /// - Throws: ошибку исполнения (`VocabularyStoreError`, `ModelStoreError` и т.п.), если
    ///   реальное удаление на диске провалилось — вызывающая сторона (будущий экран
    ///   подтверждений) отвечает за то, чтобы показать её человеку, тем же приёмом, каким
    ///   `VocabularyView.removeEntry` уже показывает `writeFailure` из падения на диске.
    func confirm(id: UUID) throws {
        guard status(of: id) == .pending, let entry = entries[id] else { return }
        if case .forgetVoice(_, let valid, _) = entry.action, !valid() {
            deny(id: id)
            return
        }
        if case .removeProfile(_, let valid, _) = entry.action, !valid() {
            deny(id: id)
            return
        }
        entries[id]?.request = decide(entry.request, as: .confirmed)
        try perform(entry.action)
    }

    /// Человек нажал «отклонить» — заявке не нужно ждать TTL, чтобы агент получил явный ответ
    /// «нет» вместо простоя до истечения окна (см. `MCPConfirmationLogic.Status.denied`).
    func deny(id: UUID) {
        guard status(of: id) == .pending, let entry = entries[id] else { return }
        entries[id]?.request = decide(entry.request, as: .denied)
    }

    // MARK: - Исполнение (приватно этому типу)

    /// Настоящее удаление — единственное место во всём MCP-контуре, где эти два вызова вообще
    /// происходят. `MCPDestructiveTools` этого метода не видит и ссылки на него не имеет.
    private func perform(_ action: Action) throws {
        switch action {
        case .forgetVoice(_, _, let remove): try remove()
        case .removeProfile(_, _, let remove): remove()
        case .removeVocabularyWords(let words):
            // Каждое слово удаляется отдельно: правило, которого уже нет, — не ошибка
            // (`VocabularyEditing.remove` молчит об отсутствии), и одно такое слово в пачке
            // не должно отменять удаление остальных, которые человек подтвердил.
            for word in words {
                try vocabulary.remove(word: word)
            }
        case .removeModel(let model):
            // Модель, удалённая другим путём между подачей заявки и подтверждением (например,
            // человек убрал её из Models library, пока агент ждал ответа), — не повод звать
            // `remove` второй раз: `installedModels()` говорит, что реально стоит на диске
            // прямо сейчас, а не что было установлено в момент заявки.
            guard modelStore.installedModels().contains(where: { $0.identifier == model.identifier }) else {
                return
            }
            try modelStore.remove(model)
        }
    }

    // MARK: - Дедупликация по цели (REV-2)

    /// Общая логика всех трёх `submit*` выше: цель, уже поданная и ещё не «протухшая»
    /// (`isStillValid(_:)`), не заводит вторую заявку — она либо ещё `pending` (тогда агент
    /// получает тот же `id` и тот же `summary`, что и при первом вызове), либо уже решена или
    /// истекла (тогда агент получает тот же `id` вместе с явным текстом статуса вместо свежего
    /// `summary`). Только когда подходящей активной заявки нет, заводится новая — ровно так,
    /// как вело себя `insert(summary:action:)` до REV-2.
    private func submit(
        target: Target,
        action: Action,
        freshSummary: () -> String
    ) -> (id: UUID, summary: String) {
        purgeStaleEntries()
        if let existingID = existingID(for: target), isStillValid(existingID) {
            let currentStatus = status(of: existingID)
            if currentStatus == .pending, let entry = entries[existingID] {
                return (existingID, entry.summary)
            }
            return (existingID, MCPConfirmationLogic.message(for: currentStatus))
        }
        let summary = freshSummary()
        let id = insert(summary: summary, action: action)
        return (id, summary)
    }

    /// Первая заявка в `entries`, чьё действие метит ту же логическую цель — `nil`, если такой
    /// нет (в том числе если она уже вычищена `purgeStaleEntries()`).
    private func existingID(for target: Target) -> UUID? {
        entries.first { _, entry in self.target(for: entry.action) == target }?.key
    }

    private func target(for action: Action) -> Target {
        switch action {
        case .forgetVoice(let id, _, _): return .voice(id)
        case .removeProfile(let id, _, _): return .profile(id)
        case .removeVocabularyWords(let words):
            return .vocabularyWords(Set(words.map(VocabularyEntry.matchKey(for:))).sorted())
        case .removeModel(let model):
            return .model(model.identifier)
        }
    }

    /// Заявка, уже подтверждённая, чья цель с тех пор снова стала истинной так же, как была
    /// до удаления (REV-21) — не тот же самый запрос, каким его видел человек: правило словаря
    /// или модель, которых `summary` описывал как удаляемые, к моменту повторного вызова снова
    /// существуют, а значит подтверждённое «удалено» из памяти этой заявки уже не описывает
    /// нынешнее положение вещей. Тот же принцип и та же форма проверки, что уже применяется к
    /// разрешению на путь (символическая ссылка, подменённая после подтверждения, REV-4) —
    /// сверка решения с текущим состоянием объекта, а не слепое доверие сохранённому статусу:
    ///
    /// - словарь: подтверждённое удаление слова остаётся действительным для дедупликации, пока
    ///   запись с тем же `matchKey` не появится в `vocabulary.list()` снова — появление означает,
    ///   что кто-то (в частности, `vocabulary_add`, который решением владельца продукта не
    ///   требует подтверждения) добавил **новое** правило с тем же словом уже после удаления,
    ///   и следующий `vocabulary_remove` на это слово обязан завести новую заявку, а не отчитаться
    ///   о судьбе давно исполненной;
    /// - модель: симметрично, по присутствию идентификатора в `modelStore.installedModels()`;
    /// - путь: без изменений — поведение REV-4 сохранено как было.
    ///
    /// Рассматривался и более простой вариант — считать подтверждённую заявку негодной для
    /// дедупликации сразу по исполнении, не дожидаясь признаков пересоздания цели. Он отвергнут:
    /// у `vocabulary_remove`/`model_remove` нет поля `id` в схеме (см. doc-комментарий у `Target`
    /// выше), и единственный способ агента узнать исход своей же заявки — повторить тот же вызов
    /// **сразу после** подтверждения человеком, когда цель ещё не пересоздана. Инвалидация по
    /// одному факту исполнения ловила бы ровно этот законный повторный опрос точно так же, как
    /// и настоящее пересоздание, и создавала бы для него новую заявку — то есть чинила бы REV-21
    /// ценой возврата REV-2. Проверка по фактическому состоянию объекта различает эти два случая
    /// правильно: пока слова/модели снова нет, подтверждённая заявка остаётся действительной
    /// свидетельницей своего собственного исхода; как только оно снова появилось — цель признана
    /// новой.
    private func isStillValid(_ id: UUID) -> Bool {
        guard let entry = entries[id] else { return false }
        guard status(of: id) == .confirmed else { return true }
        switch entry.action {
        case .removeProfile, .forgetVoice: return true
        case .removeVocabularyWords:
            guard case .vocabularyWords(let matchKeys) = target(for: entry.action) else { return true }
            let present = Set(((try? vocabulary.list()) ?? []).map(\.matchKey))
            // Подтверждённая заявка остаётся свидетельством, только пока **ни одно** из слов
            // пачки не вернулось в словарь: вернувшееся слово человек добавил заново уже после
            // своего «да», и повторять по нему старое решение молча нельзя.
            return matchKeys.allSatisfy { !present.contains($0) }
        case .removeModel(let model):
            let stillAbsent = !modelStore.installedModels().contains { $0.identifier == model.identifier }
            return stillAbsent
        }
    }

    /// Ограничивает рост `entries` (REV-9): агент, спамящий заявками на разные цели (например,
    /// разные пути вне allowlist), не должен раздувать словарь заявок без предела. Не чистит
    /// заявку сразу в момент решения или истечения TTL — иначе агент, ещё не успевший
    /// переспросить статус тем же вызовом (REV-2, AC9), увидел бы `unknown` вместо честного
    /// confirmed/denied/expired. Вместо этого у решённой или истёкшей заявки есть второе, более
    /// широкое окно — тот же `ttl`, но отсчитанный от создания заявки, а не от момента решения:
    /// пока заявка суммарно не старше `2 * ttl`, `status(of:)` и повторная подача по той же цели
    /// продолжают отвечать её настоящим исходом. Истечение этого окна — не ошибка, а тот самый
    /// случай, для которого существует статус `.unknown` («опечатанный или уже вычищенный `id`»,
    /// см. doc-комментарий `MCPConfirmationLogic.status(of:now:)`).
    private func purgeStaleEntries() {
        let cutoff = now().addingTimeInterval(-2 * ttl)
        entries = entries.filter { _, entry in entry.request.createdAt > cutoff }
    }

    // MARK: - Вспомогательное

    private func insert(summary: String, action: Action) -> UUID {
        let id = UUID()
        entries[id] = Entry(
            request: MCPConfirmationLogic.Request(id: id, createdAt: now(), ttl: ttl),
            summary: summary,
            action: action
        )
        return id
    }

    private func decide(
        _ request: MCPConfirmationLogic.Request,
        as decision: MCPConfirmationLogic.Decision
    ) -> MCPConfirmationLogic.Request {
        MCPConfirmationLogic.Request(id: request.id, createdAt: request.createdAt, ttl: request.ttl, decision: decision)
    }

    /// Текст заявки на пачку. Каждое правило названо отдельной строкой, а не числом: человек
    /// подтверждает удаление конкретных правил, и «удалить 7 правил» не даёт ему возможности
    /// заметить среди них то, которое он терять не собирался.
    private func vocabularyRemovalSummary(for words: [String]) -> String {
        let entries = (try? vocabulary.list()) ?? []
        let lines = words.map { word -> String in
            let existing = entries.first { $0.matchKey == VocabularyEntry.matchKey(for: word) }
            guard let existing else {
                return Localized.text("\"\(word)\" — no rule currently matches this word")
            }
            return existing.replacement.isEmpty
                ? Localized.text("\"\(existing.word)\" — a term: spelling/casing fix only, no substitution")
                : "\"\(existing.word)\" → \"\(existing.replacement)\""
        }

        guard lines.count > 1 else {
            return Localized.text("Remove the vocabulary rule: \(lines.first ?? "").")
        }
        return Localized.text("Remove \(lines.count) vocabulary rules:")
            + "\n" + lines.map { "• \($0)" }.joined(separator: "\n")
    }

    private func modelRemovalSummary(for model: ModelDescriptor) -> String {
        Localized.text("""
            Remove \"\(model.displayName)\" from disk, \
            freeing \(Self.formatBytes(model.approximateTotalSizeBytes)).
            """)
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        // Текст уходит человеку в окно подтверждения, а не агенту, — значит и единицы
        // измерения обязаны быть на языке интерфейса, а не на языке системы.
        bytes.formatted(.byteCount(style: .file).locale(Localized.locale))
    }
}
