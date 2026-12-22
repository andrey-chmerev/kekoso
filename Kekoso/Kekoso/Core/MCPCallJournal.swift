//
//  MCPCallJournal.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Как закончился один вызов инструмента MCP — грубее, чем `MCPToolOutcome`, потому что журналу
/// не нужен ни текст расшифровки, ни `structuredContent`: только то, что человек, открывший
/// раздел MCP в настройках, спросит про прошедший вызов («что это было и чем кончилось»).
nonisolated enum MCPCallJournalOutcome: Sendable, Hashable {
    case succeeded
    case awaitingConfirmation
    case denied(MCPDenial)
    case failed

    init(_ outcome: MCPToolOutcome) {
        switch outcome {
        case .text:
            self = .succeeded
        case .awaitingConfirmation:
            self = .awaitingConfirmation
        case .denied(let denial):
            self = .denied(denial)
        case .failed:
            self = .failed
        }
    }
}

/// Одна запись журнала вызовов MCP (R19, AC23) — время вызова, кто звал (`clientInfo.name` из
/// провода, не PID и не путь бинарника: это то немногое, что различает нескольких агентов на
/// одной машине, см. doc-комментарий `MCPClientInfo`), какой инструмент и чем кончилось.
nonisolated struct MCPCallJournalEntry: Sendable, Hashable {
    let timestamp: Date
    let clientName: String
    let tool: String
    let outcome: MCPCallJournalOutcome
}

/// Журнал вызовов инструментов MCP — единственное место, где приложение запоминает, какой
/// агент когда и что вызывал (R19, R20, AC23).
///
/// Не персистентный и не ограничен диском нарочно: это не замена `TranscriptHistory` (текст
/// расшифровки там же, где и всегда) и не журнал аудита для внешней проверки, а память одной
/// работающей сессии приложения для человека, который открывает раздел MCP настроек и хочет
/// понять, что уже успел сделать агент. Хранится ограниченным хвостом (`capacity`), а не без
/// границы: сессия с агентом, который часами дёргает инструменты, не должна растить память
/// приложения безостановочно ради записей, которые всё равно интересны только недавние.
///
/// `@MainActor`, как и `MCPToolService`, который его пишет и читает, — отдельного лока не
/// заводим, потому что второго писателя у журнала не бывает по конструкции (см. doc-комментарий
/// `MCPSocketServer` про то, что диспетчеризация вызова — целиком забота этого сервиса).
@MainActor
final class MCPCallJournal {
    /// Потолок хранимых записей — see doc-комментарий типа.
    static let capacity = 200

    private(set) var entries: [MCPCallJournalEntry] = []

    init() {}

    /// Добавляет запись, обрезая журнал до `capacity` со старого конца при переполнении.
    func record(_ entry: MCPCallJournalEntry) {
        entries.append(entry)
        guard entries.count > Self.capacity else { return }
        entries.removeFirst(entries.count - Self.capacity)
    }
}
