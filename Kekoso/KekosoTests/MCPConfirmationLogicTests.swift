//
//  MCPConfirmationLogicTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// `MCPConfirmationLogic` — машина состояний заявки на разрушительное действие
/// (`vocabulary_remove` / `model_remove`), которую агент только создаёт, а выполняет —
/// после явного нажатия — человек. Каждый тест закрывает один пункт из R11/AC9: без него
/// агент рано или поздно решит, что удаление случилось, хотя человек к экрану не подходил.
@Suite("MCPConfirmationLogic — срок жизни заявки на подтверждение")
struct MCPConfirmationLogicTests {
    private let createdAt = Date(timeIntervalSince1970: 1_000_000)
    private let ttl: TimeInterval = 60

    @Test("До истечения TTL заявка без решения — pending")
    func pendingBeforeDeadline() {
        let request = MCPConfirmationLogic.Request(id: UUID(), createdAt: createdAt, ttl: ttl)
        let now = createdAt.addingTimeInterval(ttl - 1)

        #expect(MCPConfirmationLogic.status(of: request, now: now) == .pending)
    }

    @Test("По истечении TTL заявка переходит в expired, и повторный опрос получает именно expired")
    func expiredAfterDeadlineOnRepeatedPoll() {
        let request = MCPConfirmationLogic.Request(id: UUID(), createdAt: createdAt, ttl: ttl)
        let firstPollAfterDeadline = createdAt.addingTimeInterval(ttl + 1)
        let secondPollMuchLater = createdAt.addingTimeInterval(ttl + 3_600)

        #expect(MCPConfirmationLogic.status(of: request, now: firstPollAfterDeadline) == .expired)
        #expect(MCPConfirmationLogic.status(of: request, now: secondPollMuchLater) == .expired)
    }

    @Test("Подтверждённая заявка не истекает задним числом: решение до дедлайна, опрос после")
    func confirmedDoesNotExpireRetroactively() {
        let request = MCPConfirmationLogic.Request(
            id: UUID(),
            createdAt: createdAt,
            ttl: ttl,
            decision: .confirmed
        )
        let pollLongAfterDeadline = createdAt.addingTimeInterval(ttl + 3_600)

        #expect(MCPConfirmationLogic.status(of: request, now: pollLongAfterDeadline) == .confirmed)
    }

    @Test("Отклонённая заявка так же не истекает задним числом и остаётся denied")
    func deniedDoesNotExpireRetroactively() {
        let request = MCPConfirmationLogic.Request(
            id: UUID(),
            createdAt: createdAt,
            ttl: ttl,
            decision: .denied
        )
        let pollLongAfterDeadline = createdAt.addingTimeInterval(ttl + 3_600)

        #expect(MCPConfirmationLogic.status(of: request, now: pollLongAfterDeadline) == .denied)
    }

    @Test("Опрос по неизвестному UUID даёт unknown, а не pending")
    func unknownRequestIsNotPending() {
        let status = MCPConfirmationLogic.status(of: nil, now: createdAt)

        #expect(status == .unknown)
        #expect(status != .pending)
    }

    @Test("Граница ровно в момент TTL уже истекшая — now == deadline даёт expired, а не pending")
    func exactDeadlineBoundaryIsExpired() {
        let request = MCPConfirmationLogic.Request(id: UUID(), createdAt: createdAt, ttl: ttl)
        let exactDeadline = createdAt.addingTimeInterval(ttl)
        let justBeforeDeadline = createdAt.addingTimeInterval(ttl).addingTimeInterval(-0.001)

        #expect(MCPConfirmationLogic.status(of: request, now: exactDeadline) == .expired)
        #expect(MCPConfirmationLogic.status(of: request, now: justBeforeDeadline) == .pending)
    }

    @Test("Текст для агента различается у всех статусов, и только confirmed читается как «сделано»")
    func messagesDifferPerStatusAndOnlyConfirmedReadsAsDone() {
        let statuses: [MCPConfirmationLogic.Status] = [.pending, .confirmed, .denied, .expired, .unknown]
        let messages = statuses.map(MCPConfirmationLogic.message(for:))

        #expect(Set(messages).count == statuses.count)

        let confirmedMessage = MCPConfirmationLogic.message(for: .confirmed)
        #expect(confirmedMessage.contains("performed"))

        let nonConfirmedMessages = [
            MCPConfirmationLogic.message(for: .pending),
            MCPConfirmationLogic.message(for: .denied),
            MCPConfirmationLogic.message(for: .expired),
            MCPConfirmationLogic.message(for: .unknown)
        ]
        let phrasesThatDoNotClaimCompletion = ["not performed", "Waiting", "Create a new request"]
        for message in nonConfirmedMessages {
            #expect(message != confirmedMessage)
            #expect(phrasesThatDoNotClaimCompletion.contains { message.contains($0) })
        }
    }
}
