//
//  MCPToolService.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

@MainActor
final class MCPToolService {
    /// Причина отказа, которую видит агент, когда переключатель MCP выключен настройками
    /// (AC22) — текст называет ровно то действие, которое решает проблему.
    static let disabledReason = "MCP is turned off in Kekoso's Settings — enable it to use this tool."

    private let handlers: [any MCPToolHandling]
    private let preferences: AppPreferences
    private let journal: MCPCallJournal
    private let now: () -> Date

    init(
        handlers: [any MCPToolHandling],
        preferences: AppPreferences,
        journal: MCPCallJournal,
        now: @escaping () -> Date = Date.init
    ) {
        self.handlers = handlers
        self.preferences = preferences
        self.journal = journal
        self.now = now
    }

    /// Выключенный канал отклоняет вызов до выбора обработчика.
    func handle(
        _ request: MCPWireRequest,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        guard preferences.mcpEnabled else {
            return record(.denied(.disabled(Self.disabledReason)), for: request)
        }

        guard let handler = handlers.first(where: { $0.canHandle(tool: request.tool) }) else {
            return record(.failed(MCPToolError("Unknown MCP tool \"\(request.tool)\".")), for: request)
        }

        let outcome = await handler.run(request, progress: progress)
        return record(outcome, for: request)
    }

    /// Записывает исход в журнал (R19, AC23) и возвращает его же — так вызывающая ветка
    /// `handle` остаётся однострочной на каждом отказе, вместо повторения одной и той же пары
    /// «сформировать запись, затем вернуть значение» на каждом `guard`.
    @discardableResult
    private func record(_ outcome: MCPToolOutcome, for request: MCPWireRequest) -> MCPToolOutcome {
        journal.record(MCPCallJournalEntry(
            timestamp: now(),
            clientName: request.clientInfo.name,
            tool: request.tool,
            outcome: MCPCallJournalOutcome(outcome)
        ))
        return outcome
    }
}
