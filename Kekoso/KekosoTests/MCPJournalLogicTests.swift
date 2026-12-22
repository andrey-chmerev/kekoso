//
//  MCPJournalLogicTests.swift
//  KekosoTests
//

import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

/// Тесты чистой логики двух вьюх раздела MCP: очереди подтверждений (`MCPConfirmationListView`)
/// и журнала вызовов (`MCPJournalView`) — R19, AC23.
///
/// TTL заявок здесь не участвует напрямую (это уже проверено `MCPConfirmationLogicTests` и
/// `MCPConfirmationQueueTests`): логика этого файла принимает статус готовым значением через
/// замыкание, а не считает его сама, поэтому здесь нет ни одного `sleep` и ни одной подставной
/// даты.
@Suite("Очередь подтверждений и журнал вызовов MCP — чистая логика (MCPJournalLogic)")
struct MCPJournalLogicTests {

    // MARK: - Очередь подтверждений: что именно произойдёт

    @Test("Строка очереди несёт summary без изменений — человек видит ровно то, что предстоит")
    func confirmationRowCarriesSummaryVerbatim() {
        let id = UUID()
        let summary = "Remove \"Big Model\" from disk, freeing 4.2 GB."

        let rows = MCPConfirmationListLogic.rows(
            for: [(id: id, summary: summary)],
            status: { _ in .pending }
        )

        #expect(rows.map(\.summary) == [summary])
    }

    // MARK: - Истёкшая заявка видна, но без кнопки подтверждения

    @Test("Просроченная заявка остаётся в списке как expired и не предлагает кнопку подтверждения")
    func expiredConfirmationHidesConfirmButton() {
        let id = UUID()

        let rows = MCPConfirmationListLogic.rows(
            for: [(id: id, summary: "Allow Kekoso to read \"/tmp/notes.txt\".")],
            status: { _ in .expired }
        )

        #expect(rows.count == 1)
        #expect(rows[0].isExpired)
        #expect(!MCPConfirmationListLogic.showsConfirmButton(rows[0]))
    }

    @Test("Заявка, ещё ожидающая решения, предлагает кнопку подтверждения")
    func pendingConfirmationShowsConfirmButton() {
        let id = UUID()

        let rows = MCPConfirmationListLogic.rows(
            for: [(id: id, summary: "Remove the vocabulary rule for \"Kekoso\".")],
            status: { _ in .pending }
        )

        #expect(rows.count == 1)
        #expect(!rows[0].isExpired)
        #expect(MCPConfirmationListLogic.showsConfirmButton(rows[0]))
    }

    @Test("Решённая или неизвестная заявка пропадает из списка совсем")
    func resolvedOrUnknownConfirmationDisappears() {
        let confirmedID = UUID()
        let deniedID = UUID()
        let unknownID = UUID()
        let known: [(id: UUID, summary: String)] = [
            (confirmedID, "confirmed one"),
            (deniedID, "denied one"),
            (unknownID, "unknown one")
        ]
        let statuses: [UUID: MCPConfirmationLogic.Status] = [
            confirmedID: .confirmed,
            deniedID: .denied,
            unknownID: .unknown
        ]

        let rows = MCPConfirmationListLogic.rows(for: known, status: { statuses[$0] ?? .unknown })

        #expect(rows.isEmpty)
    }

    // MARK: - Журнал: каждый вызов несёт время, клиента, инструмент и исход (AC23)

    @Test("Каждая запись журнала показывает время, клиента, инструмент и исход")
    func journalRowCarriesTimeClientToolAndOutcome() {
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let entry = MCPCallJournalEntry(
            timestamp: timestamp,
            clientName: "claude-desktop",
            tool: "vocabulary_remove",
            outcome: .succeeded
        )

        let rows = MCPJournalLogic.rows(for: [entry], now: timestamp, calendar: .current)

        #expect(rows.count == 1)
        #expect(rows[0].clientName == "claude-desktop")
        #expect(rows[0].tool == "vocabulary_remove")
        #expect(rows[0].outcomeText == "Succeeded")
        #expect(!rows[0].timeText.isEmpty)
    }

    @Test("Свежие записи журнала идут первыми — свежее сверху, как в History")
    func journalRowsAreNewestFirst() {
        let older = MCPCallJournalEntry(
            timestamp: Date(timeIntervalSince1970: 1_000),
            clientName: "agent-a",
            tool: "model_list",
            outcome: .succeeded
        )
        let newer = MCPCallJournalEntry(
            timestamp: Date(timeIntervalSince1970: 2_000),
            clientName: "agent-b",
            tool: "model_remove",
            outcome: .failed
        )

        let rows = MCPJournalLogic.rows(for: [older, newer])

        #expect(rows.map(\.clientName) == ["agent-b", "agent-a"])
    }

    // MARK: - Пустой журнал — честное пустое состояние

    @Test("Пустой журнал не даёт строк, а предлагает объясняющий текст пустого состояния")
    func emptyJournalShowsHonestEmptyState() {
        let rows = MCPJournalLogic.rows(for: [])

        #expect(rows.isEmpty)
        #expect(!MCPJournalLogic.emptyStateTitle.isEmpty)
        #expect(!MCPJournalLogic.emptyStateExplanation.isEmpty)
    }

    // MARK: - Журнал не показывает содержимое расшифровок

    @Test("Успешный вызов transcribe не протаскивает текст расшифровки в журнал")
    func journalNeverLeaksTranscriptText() {
        let secretTranscript = "the quarterly numbers are confidential, do not repeat this"
        let outcome = MCPCallJournalOutcome(.text(secretTranscript, structured: nil))
        let entry = MCPCallJournalEntry(
            timestamp: Date(),
            clientName: "claude-desktop",
            tool: "transcribe_file",
            outcome: outcome
        )

        let rows = MCPJournalLogic.rows(for: [entry])

        #expect(rows.count == 1)
        #expect(rows[0].outcomeText == "Succeeded")
        #expect(!rows[0].outcomeText.contains(secretTranscript))
    }

    /// Свойство шире, чем один вид отказа: текст исхода в журнале — фиксированная
    /// классификация, и полезная нагрузка отказа в него не попадает никогда. Проверялось на
    /// `.pathNotAllowed`, который нёс путь от агента; тот вид отказа снят вместе с проверкой
    /// путей, и роль носителя нагрузки здесь теперь играет `.disabled`.
    @Test("Отказ не протаскивает свою полезную нагрузку в текст исхода журнала")
    func journalDenialDoesNotLeakItsPayload() {
        let sensitivePath = "/Users/sample/Documents/Private/passwords.txt"
        let entry = MCPCallJournalEntry(
            timestamp: Date(),
            clientName: "claude-desktop",
            tool: "transcribe_file",
            outcome: .denied(.disabled(sensitivePath))
        )

        let rows = MCPJournalLogic.rows(for: [entry])

        #expect(rows.count == 1)
        #expect(!rows[0].outcomeText.contains(sensitivePath))
    }

    @Test("Каждый вид исхода получает свой фиксированный текст")
    func everyOutcomeKindGetsItsOwnFixedText() {
        #expect(MCPJournalLogic.outcomeText(.succeeded) == "Succeeded")
        #expect(MCPJournalLogic.outcomeText(.awaitingConfirmation) == "Awaiting confirmation")
        #expect(MCPJournalLogic.outcomeText(.denied(.disabled("off"))) == "Denied (tool disabled)")
        #expect(MCPJournalLogic.outcomeText(.failed) == "Failed")
    }
}
