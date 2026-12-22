//
//  MCPJournalView.swift
//  Kekoso
//

import KekosoMCPKit
import SwiftUI

/// Решения журнала вызовов MCP (R19, AC23), вынесенные из вьюхи ради теста без живого
/// интерфейса.
///
/// Журнал существует, чтобы человек, открывший раздел MCP, ответил себе на вопрос «что уже
/// успел сделать агент» — время, кто звал, какой инструмент, чем кончилось. Он намеренно не
/// показывает **что именно было сказано** в расшифровке: `MCPCallJournalOutcome` (см.
/// `MCPCallJournal.swift`) уже огрубляет исход до одного из четырёх случаев без текста, и эта
/// логика ни в одном из них текст обратно не восстанавливает — иначе журнал сам стал бы тем
/// over-sharing, ради отказа от которого MCP-агенту не дан инструмент чтения истории расшифровок.
nonisolated enum MCPJournalLogic {
    /// Одна строка журнала. `id` синтетический (порядковый номер после сортировки), а не из
    /// `MCPCallJournalEntry` — у записи журнала нет собственного идентификатора, и заводить
    /// его тому типу ради одной этой вьюхи означало бы тащить UI-заботу в `Core`.
    struct Row: Identifiable, Equatable {
        let id: String
        let timeText: String
        let clientName: String
        let tool: String
        let outcomeText: String
        let tone: KekosoTheme.SemanticTone
    }

    /// Строит строки журнала, свежие сверху — тот же порядок чтения, что и `HistoryView`:
    /// человек, открывший раздел, обычно спрашивает «что случилось только что», а не листает
    /// вниз в поисках последнего вызова.
    static func rows(for entries: [MCPCallJournalEntry], now: Date = Date(), calendar: Calendar = .current) -> [Row] {
        entries.reversed().enumerated().map { offset, entry in
            Row(
                id: "\(offset)",
                timeText: timeText(entry.timestamp, now: now, calendar: calendar),
                clientName: entry.clientName,
                tool: entry.tool,
                outcomeText: outcomeText(entry.outcome),
                tone: tone(for: entry.outcome)
            )
        }
    }

    /// Текст исхода — свой фиксированный текст на каждый случай `MCPCallJournalOutcome`, и ни
    /// один из них не несёт содержимого, кроме заранее известного набора слов: `.succeeded` не
    /// восстанавливает текст расшифровки (тот отброшен уже на входе, в `MCPCallJournalOutcome.init`),
    /// а `.denied` печатает только классификацию отказа — ровно то немногое, что нужно, чтобы
    /// понять исход, не читая аргументы вызова.
    static func outcomeText(_ outcome: MCPCallJournalOutcome) -> String {
        switch outcome {
        case .succeeded:
            return Localized.text("Succeeded")
        case .awaitingConfirmation:
            return Localized.text("Awaiting confirmation")
        case .denied(let denial):
            return Localized.text("Denied (\(denialReasonText(denial)))")
        case .failed:
            return Localized.text("Failed")
        }
    }

    private static func denialReasonText(_ denial: MCPDenial) -> String {
        switch denial {
        case .disabled:
            return Localized.text("tool disabled")
        }
    }

    /// Тон строки — тревога у отказа и провала, второстепенный текст у остального. Тот же
    /// приём, что `HistoryLogic.tone(for:)`: решение принимается здесь, а не условием прямо в
    /// `.foregroundStyle` вьюхи.
    static func tone(for outcome: MCPCallJournalOutcome) -> KekosoTheme.SemanticTone {
        switch outcome {
        case .succeeded, .awaitingConfirmation:
            return .secondary
        case .denied, .failed:
            return .warning
        }
    }

    private static func timeText(_ date: Date, now: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Localized.locale
        if calendar.isDate(date, inSameDayAs: now) {
            formatter.setLocalizedDateFormatFromTemplate("jmm")
        } else {
            formatter.setLocalizedDateFormatFromTemplate("dMMMjmm")
        }
        return formatter.string(from: date)
    }

    static var emptyStateTitle: String { Localized.text("No calls yet") }
    static var emptyStateExplanation: String {
        Localized.text("""
            Every tool call a connected agent makes shows up here — when it happened, which agent \
            called, which tool, and how it ended. Never the transcript text itself.
            """)
    }
}

/// Раздел «Call journal» внутри MCP: время, клиент, инструмент и исход каждого вызова, который
/// сделал подключённый агент (R19, AC23) — не замена `HistoryView` и не аудит для внешней
/// проверки, а память одной работающей сессии, чтобы человек видел, что уже успел сделать агент.
struct MCPJournalView: View {
    /// `MCPCallJournal.entries` на момент чтения. Замыкание, а не прямая ссылка на
    /// `MCPCallJournal`: вьюха самодостаточна и превьюшится без живого `@MainActor`-сервиса.
    let entries: () -> [MCPCallJournalEntry]

    @State private var rows: [MCPJournalLogic.Row]

    init(entries: @escaping () -> [MCPCallJournalEntry] = { [] }) {
        self.entries = entries
        // Читается здесь, а не в `.task`: тот выполняется после первого кадра, и раздел
        // успевал бы мигнуть пустым журналом человеку, у которого агент уже что-то вызвал —
        // тот же довод, что у `HistoryView.init`.
        _rows = State(initialValue: MCPJournalLogic.rows(for: entries()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Call journal")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)

            if rows.isEmpty {
                emptyState
            } else {
                VStack(spacing: 6) {
                    ForEach(rows) { row in
                        journalRow(row)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
        .task { await pollWhileVisible() }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(MCPJournalLogic.emptyStateTitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(KekosoTheme.textSecondary)
            Text(MCPJournalLogic.emptyStateExplanation)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func journalRow(_ row: MCPJournalLogic.Row) -> some View {
        HStack(spacing: 8) {
            Text(row.timeText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(KekosoTheme.textTertiary)
                .frame(width: 96, alignment: .leading)

            Text(row.clientName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(KekosoTheme.textPrimary)
                .lineLimit(1)
                .frame(width: 120, alignment: .leading)

            Text(row.tool)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(KekosoTheme.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(row.outcomeText)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(KekosoTheme.color(for: row.tone))
        }
        .padding(.vertical, 4)
    }
    /// Журнал пополняет **агент**, а не человек: без периодического перечитывания список
    /// вызовов, прочитанный при появлении раздела, застывал бы на месте, и человек, открывший
    /// журнал посмотреть, что там делает агент, видел бы состояние на момент открытия. Тот же
    /// приём и тот же интервал, что у очереди подтверждений
    /// (`MCPConfirmationListLogic.pollInterval`) — второй константы для того же решения
    /// заводить незачем.
    private func pollWhileVisible() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: MCPConfirmationListLogic.pollInterval)
            guard !Task.isCancelled else { return }
            rows = MCPJournalLogic.rows(for: entries())
        }
    }
}

#Preview("Call journal — пусто") {
    MCPJournalView()
        .padding(24)
        .frame(width: 560)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}

#Preview("Call journal — заполнен") {
    MCPJournalView(entries: {
        [
            MCPCallJournalEntry(
                timestamp: Date().addingTimeInterval(-3600),
                clientName: "claude-desktop",
                tool: "vocabulary_list",
                outcome: .succeeded
            ),
            MCPCallJournalEntry(
                timestamp: Date().addingTimeInterval(-1800),
                clientName: "claude-desktop",
                tool: "model_remove",
                outcome: .awaitingConfirmation
            ),
            MCPCallJournalEntry(
                timestamp: Date(),
                clientName: "codex-cli",
                tool: "model_install",
                outcome: .failed
            )
        ]
    })
    .padding(24)
    .frame(width: 560)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
