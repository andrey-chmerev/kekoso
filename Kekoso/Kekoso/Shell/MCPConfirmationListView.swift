//
//  MCPConfirmationListView.swift
//  Kekoso
//

import KekosoMCPKit
import SwiftUI

/// Решения очереди подтверждений разрушительных MCP-инструментов (R19, AC23), вынесенные из
/// вьюхи ради теста без живой `MCPConfirmationQueue` и без TTL.
///
/// `MCPConfirmationQueue.pendingConfirmations` перестаёт отдавать заявку в тот момент, когда
/// её TTL истёк (см. doc-комментарий `pendingConfirmations` — оно нарочно фильтрует только
/// `.pending`): иначе список путался бы с «сейчас ожидает ответа». Но человек, который
/// отвернулся от экрана на несколько минут, не должен увидеть, что заявка просто исчезла —
/// это читается либо как «агент передумал сам», либо как «моё решение потерялось», и оба
/// прочтения ложные. Поэтому вьюха запоминает однажды увиденные заявки сама (`id`+`summary`)
/// и на каждый показ переспрашивает у очереди актуальный статус по этому же `id` — а что
/// показывать по каждому статусу, решает эта чистая функция.
nonisolated enum MCPConfirmationListLogic {
    /// Одна строка списка, какой её видит человек. Очередь отдаёт только `id` и `summary`
    /// (`MCPConfirmationQueue.PendingConfirmation` не знает своего статуса сама), `isExpired`
    /// добавляется здесь по отдельно опрошенному `MCPConfirmationLogic.Status`.
    struct Row: Identifiable, Equatable {
        let id: UUID
        let summary: String
        let isExpired: Bool
    }

    /// Строит строки из «известных» заявок и статуса каждой на данный момент.
    ///
    /// Заявка, решённая человеком (`confirmed`/`denied`) или вовсе не найденная очередью
    /// (`unknown`), пропадает из списка совсем — решать по ней больше нечего, и оставлять тень
    /// от неё означало бы врать о непринятом решении. `pending` и `expired` остаются видны:
    /// разница между ними — только в том, предлагается ли кнопка подтверждения
    /// (`showsConfirmButton`).
    static func rows(
        for known: [(id: UUID, summary: String)],
        status: (UUID) -> MCPConfirmationLogic.Status
    ) -> [Row] {
        known.compactMap { entry in
            switch status(entry.id) {
            case .pending:
                return Row(id: entry.id, summary: entry.summary, isExpired: false)
            case .expired:
                return Row(id: entry.id, summary: entry.summary, isExpired: true)
            case .confirmed, .denied, .unknown:
                return nil
            }
        }
    }

    /// Подтверждать нечего у просроченной заявки (AC9): кнопка обязана исчезнуть целиком, а не
    /// остаться нажимаемой ради действия, которое, возможно, агент уже перестал ждать. Та же
    /// проверка решает и видимость кнопки «Deny» во вьюхе — отклонять уже решённое TTL-ом
    /// заявке тоже нечего.
    static func showsConfirmButton(_ row: Row) -> Bool {
        !row.isExpired
    }

    /// Как часто раздел перечитывает очередь, пока он на экране.
    ///
    /// Опрос, а не подписка, потому что подписываться не на что: `MCPConfirmationQueue` —
    /// обычный `@MainActor`-класс, не `@Observable`, и заявку в него кладёт **агент**, а не
    /// человек за клавиатурой. Ни одно состояние SwiftUI при этом не меняется, тело вьюхи не
    /// пересобирается, и список, прочитанный один раз при появлении раздела, оставался бы
    /// пустым ровно тогда, когда в нём появилось то единственное, ради чего он существует.
    /// Секунда — предел, за которым человек, переключившийся в Kekoso подтвердить действие,
    /// начинает думать, что заявка потерялась; цена опроса — чтение массива из единиц
    /// элементов на главном акторе, и только пока раздел виден (`.task` снимается вместе
    /// с вьюхой).
    ///
    /// Тот же опрос закрывает и вторую половину задачи: истечение TTL — тоже событие без
    /// участия человека, и без периодического пересчёта строка «ожидает» так и висела бы
    /// с кнопкой подтверждения у заявки, которую агент уже перестал ждать (AC9).
    static let pollInterval: Duration = .seconds(1)

    static var emptyStateTitle: String { Localized.text("Nothing waiting for you") }
    static var emptyStateExplanation: String {
        Localized.text("""
            Kekoso will show a request here whenever a connected agent asks to remove a vocabulary \
            rule or remove a model. Reading files needs no confirmation: an agent may transcribe \
            any file your account can open.
            """)
    }
}

/// Раздел «Pending confirmations» внутри MCP: то немногое, что стоит между вызовом агента и
/// удалением правила словаря, удалением модели или разрешением на путь вне разрешённых
/// каталогов (R11, R15, R19). Ничего из этого не исполняется по вызову — заявка ждёт решения
/// человека здесь.
struct MCPConfirmationListView: View {
    /// Текущие заявки очереди. Замыкание, а не прямая ссылка на `MCPConfirmationQueue`: вьюха
    /// самодостаточна и превьюшится без живого `@MainActor`-сервиса — тот же приём, что
    /// `HistoryView.load`.
    let pendingConfirmations: () -> [MCPConfirmationQueue.PendingConfirmation]

    /// `MCPConfirmationQueue.status(of:)` — опрашивается заново на каждое обновление списка,
    /// в том числе для заявок, уже пропавших из `pendingConfirmations()` (см. `MCPConfirmationListLogic`).
    let status: (UUID) -> MCPConfirmationLogic.Status

    /// `MCPConfirmationQueue.confirm(id:)` — единственный путь, которым разрушительное
    /// действие вообще может произойти (см. doc-комментарий самой очереди).
    let confirm: (UUID) throws -> Void

    /// `MCPConfirmationQueue.deny(id:)`.
    let deny: (UUID) -> Void

    /// Заявки, когда-либо увиденные этой вьюхой, в порядке появления — не то же самое, что
    /// `pendingConfirmations()` прямо сейчас: как только заявка истекает, очередь перестаёт её
    /// отдавать, а вьюха обязана продолжать её показывать (см. doc-комментарий `MCPConfirmationListLogic`).
    @State private var knownOrder: [UUID] = []
    @State private var knownSummaries: [UUID: String] = [:]
    @State private var rows: [MCPConfirmationListLogic.Row] = []
    @State private var failureText: String?

    init(
        pendingConfirmations: @escaping () -> [MCPConfirmationQueue.PendingConfirmation] = { [] },
        status: @escaping (UUID) -> MCPConfirmationLogic.Status = { _ in .unknown },
        confirm: @escaping (UUID) throws -> Void = { _ in },
        deny: @escaping (UUID) -> Void = { _ in }
    ) {
        self.pendingConfirmations = pendingConfirmations
        self.status = status
        self.confirm = confirm
        self.deny = deny
        // Читается здесь, а не в `.task`: тот выполняется после первого кадра, и раздел
        // успевал бы мигнуть пустым списком человеку, у которого прямо сейчас висит заявка —
        // тот же довод, что у `HistoryView.init`.
        let initial = pendingConfirmations()
        _knownOrder = State(initialValue: initial.map(\.id))
        _knownSummaries = State(initialValue: Dictionary(uniqueKeysWithValues: initial.map { ($0.id, $0.summary) }))
        _rows = State(initialValue: MCPConfirmationListLogic.rows(
            for: initial.map { (id: $0.id, summary: $0.summary) },
            status: status
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pending confirmations")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)

            if rows.isEmpty {
                emptyState
            } else {
                VStack(spacing: 10) {
                    ForEach(rows) { row in
                        confirmationRow(row)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
        .task { await pollWhileVisible() }
        .alert(
            "Couldn't complete this action",
            isPresented: Binding(get: { failureText != nil }, set: { if !$0 { failureText = nil } }),
            presenting: failureText
        ) { _ in
            Button("OK") { failureText = nil }
        } message: { text in
            Text(text)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(MCPConfirmationListLogic.emptyStateTitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(KekosoTheme.textSecondary)
            Text(MCPConfirmationListLogic.emptyStateExplanation)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func confirmationRow(_ row: MCPConfirmationListLogic.Row) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(row.summary)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if MCPConfirmationListLogic.showsConfirmButton(row) {
                HStack(spacing: 10) {
                    Button("Confirm") { performConfirm(row.id) }
                        .glassButton(emphasis: .prominent)
                    Button("Deny") { performDeny(row.id) }
                        .glassButton()
                }
            } else {
                Text("Expired — no longer waiting for a response")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(KekosoTheme.warning)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    /// Держит список живым, пока раздел на экране — см. `MCPConfirmationListLogic.pollInterval`
    /// о том, почему это опрос, а не подписка. `.task` отменяется вместе с исчезновением вьюхи,
    /// поэтому в фоне не крутится ничего.
    private func pollWhileVisible() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: MCPConfirmationListLogic.pollInterval)
            guard !Task.isCancelled else { return }
            refresh()
        }
    }

    private func performConfirm(_ id: UUID) {
        do {
            try confirm(id)
        } catch {
            failureText = Localized.text("Kekoso couldn't complete this action: \(error.localizedDescription)")
        }
        refresh()
    }

    private func performDeny(_ id: UUID) {
        deny(id)
        refresh()
    }

    /// Перечитывает список после каждого решения человека: подмешивает заявки, поданные с
    /// прошлого показа, пересчитывает строки и вычищает из `known…` то, что логика уже не
    /// показывает (решено или неизвестно очереди) — иначе список известных заявок рос бы
    /// без границы за время долгой сессии.
    private func refresh() {
        for item in pendingConfirmations() where knownSummaries[item.id] == nil {
            knownSummaries[item.id] = item.summary
            knownOrder.append(item.id)
        }

        rows = MCPConfirmationListLogic.rows(
            for: knownOrder.compactMap { id in knownSummaries[id].map { (id: id, summary: $0) } },
            status: status
        )

        let keep = Set(rows.map(\.id))
        knownOrder.removeAll { !keep.contains($0) }
        knownSummaries = knownSummaries.filter { keep.contains($0.key) }
    }
}

#Preview("Pending confirmations — пусто") {
    MCPConfirmationListView()
        .padding(24)
        .frame(width: 480)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}

#Preview("Pending confirmations — ожидает и просрочена") {
    let pendingID = UUID()
    let expiredID = UUID()

    return MCPConfirmationListView(
        pendingConfirmations: {
            [
                MCPConfirmationQueue.PendingConfirmation(
                    id: pendingID,
                    summary: "Remove \"Big Model\" from disk, freeing 4.2 GB."
                ),
                MCPConfirmationQueue.PendingConfirmation(
                    id: expiredID,
                    summary: "Allow Kekoso to read \"/Users/sample/Downloads/call.m4a\", which is "
                        + "outside the directories currently allowed for MCP access."
                )
            ]
        },
        status: { $0 == expiredID ? .expired : .pending }
    )
    .padding(24)
    .frame(width: 480)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
