//
//  HistoryRetentionTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

@Suite("Срок хранения истории (HistoryRetention)")
struct HistoryRetentionTests {
    /// Григорианский календарь в UTC — тесты про календарную арифметику не должны зависеть
    /// от часового пояса машины, на которой их запустили.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private func date(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        guard let date = formatter.date(from: iso) else {
            Issue.record("Не разобралась дата \(iso)")
            return Date(timeIntervalSince1970: 0)
        }
        return date
    }

    @Test("«Хранить вечно» не даёт отсечки — удалять нечего по определению")
    func foreverHasNoCutoff() {
        #expect(HistoryRetentionLogic.cutoff(from: Date(), retention: .forever, calendar: calendar) == nil)
    }

    @Test("каждый срок, кроме «вечно», даёт отсечку в прошлом")
    func everyFiniteRetentionHasCutoffInThePast() {
        let now = date("2026-08-24T12:00:00Z")
        for retention in HistoryRetention.allCases where retention != .forever {
            let cutoff = HistoryRetentionLogic.cutoff(from: now, retention: retention, calendar: calendar)
            #expect(cutoff != nil, "у \(retention.rawValue) нет отсечки")
            if let cutoff {
                #expect(cutoff < now, "отсечка \(retention.rawValue) не в прошлом")
            }
        }
    }

    @Test("сроки идут по возрастанию: день ближе к «сейчас», чем год")
    func longerRetentionMeansEarlierCutoff() {
        let now = date("2026-08-24T12:00:00Z")
        let ordered: [HistoryRetention] = [.day, .week, .twoWeeks, .month, .sixMonths, .year]
        let cutoffs = ordered.compactMap {
            HistoryRetentionLogic.cutoff(from: now, retention: $0, calendar: calendar)
        }

        #expect(cutoffs.count == ordered.count)
        #expect(cutoffs == cutoffs.sorted(by: >))
    }

    @Test("«1 месяц» считается календарём, а не тридцатью сутками")
    func monthIsCalendarMonth() {
        // 31 марта минус месяц — 28 февраля 2026 (не високосный), а вычитание 30 суток дало бы
        // 1 марта: разница в сутки, из-за которой записи удалялись бы не тогда, когда обещано.
        let now = date("2026-03-31T12:00:00Z")
        let cutoff = HistoryRetentionLogic.cutoff(from: now, retention: .month, calendar: calendar)

        #expect(cutoff == date("2026-02-28T12:00:00Z"))
    }

    @Test("запись ровно на отсечке остаётся — граница включительная")
    func recordExactlyOnCutoffSurvives() {
        let cutoff = date("2026-08-17T12:00:00Z")

        #expect(HistoryRetentionLogic.survives(date: cutoff, cutoff: cutoff))
    }

    @Test("запись на секунду старше отсечки не переживает её")
    func recordJustBeforeCutoffIsRemoved() {
        let cutoff = date("2026-08-17T12:00:00Z")
        let older = cutoff.addingTimeInterval(-1)

        #expect(!HistoryRetentionLogic.survives(date: older, cutoff: cutoff))
    }

    @Test("без отсечки переживает любая запись, включая доисторическую")
    func withoutCutoffEverythingSurvives() {
        #expect(HistoryRetentionLogic.survives(date: Date(timeIntervalSince1970: 0), cutoff: nil))
    }

    @Test("у каждого срока своя непустая подпись, и все они различны")
    func titlesAreDistinct() {
        let titles = HistoryRetention.allCases.map(\.title)

        #expect(titles.allSatisfy { !$0.isEmpty })
        #expect(Set(titles).count == HistoryRetention.allCases.count)
    }

    @Test("rawValue — ключи хранения: их набор зафиксирован")
    func rawValuesAreStable() {
        #expect(HistoryRetention.allCases.map(\.rawValue) == [
            "forever", "day", "week", "twoWeeks", "month", "sixMonths", "year"
        ])
    }
}
