//
//  UsageStatsTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты статистики главной. Проверять их на живом интерфейсе нельзя: «за прошлый месяц»
/// потребовало бы ждать месяц, а WPM — говорить в микрофон с секундомером.
@Suite("Статистика главной (UsageStatsLogic)")
struct UsageStatsTests {
    /// Фиксированный календарь: гринвич и понедельник как первый день недели. Иначе тест
    /// «текущая неделя» проходил бы или падал в зависимости от настроек машины.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.firstWeekday = 2
        return calendar
    }

    /// Дата по компонентам в том же календаре. При ошибке возвращает `.distantPast`,
    /// чтобы тест упал на утверждении, а не на развёртывании опционала.
    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        return calendar.date(from: components) ?? .distantPast
    }

    private func record(
        _ date: Date,
        words: Int,
        duration: TimeInterval? = nil
    ) -> TranscriptRecord {
        TranscriptRecord(
            date: date,
            text: Array(repeating: "слово", count: words).joined(separator: " "),
            outcome: .delivered,
            duration: duration
        )
    }

    /// Среда, 12 августа 2026.
    private var now: Date { date(2026, 8, 12) }

    // MARK: - Подсчёт слов

    @Test("слова считаются по пробелам, лишние пробелы и переводы строк не создают слов")
    func wordCountIgnoresExtraWhitespace() {
        #expect(UsageStatsLogic.wordCount("раз два три") == 3)
        #expect(UsageStatsLogic.wordCount("  раз   два \n\n три  ") == 3)
        #expect(UsageStatsLogic.wordCount("") == 0)
        #expect(UsageStatsLogic.wordCount("   \n ") == 0)
    }

    // MARK: - Границы периодов

    @Test("сегодня — от полуночи до полуночи")
    func todayCoversOneDay() {
        let interval = StatsPeriod.today.interval(now: now, calendar: calendar)

        #expect(interval?.start == date(2026, 8, 12, 0))
        #expect(interval?.end == date(2026, 8, 13, 0))
    }

    @Test("текущая неделя начинается в понедельник, прошлая — неделей раньше")
    func weekBoundaries() {
        let thisWeek = StatsPeriod.thisWeek.interval(now: now, calendar: calendar)
        let lastWeek = StatsPeriod.lastWeek.interval(now: now, calendar: calendar)

        #expect(thisWeek?.start == date(2026, 8, 10, 0))
        #expect(lastWeek?.start == date(2026, 8, 3, 0))
        #expect(lastWeek?.end == date(2026, 8, 10, 0))
    }

    @Test("текущий и прошлый месяц покрывают календарные месяцы целиком")
    func monthBoundaries() {
        let thisMonth = StatsPeriod.thisMonth.interval(now: now, calendar: calendar)
        let lastMonth = StatsPeriod.lastMonth.interval(now: now, calendar: calendar)

        #expect(thisMonth?.start == date(2026, 8, 1, 0))
        #expect(thisMonth?.end == date(2026, 9, 1, 0))
        #expect(lastMonth?.start == date(2026, 7, 1, 0))
        #expect(lastMonth?.end == date(2026, 8, 1, 0))
    }

    @Test("за всё время границ нет")
    func allTimeHasNoInterval() {
        #expect(StatsPeriod.allTime.interval(now: now, calendar: calendar) == nil)
    }

    // MARK: - Отбор записей

    @Test("в период попадают только записи внутри его границ")
    func periodFiltersRecords() {
        let records = [
            record(date(2026, 8, 12, 9), words: 5),   // сегодня
            record(date(2026, 8, 10, 9), words: 5),   // эта неделя, но не сегодня
            record(date(2026, 8, 5, 9), words: 5),    // прошлая неделя
            record(date(2026, 7, 20, 9), words: 5)    // прошлый месяц
        ]

        #expect(UsageStatsLogic.records(records, in: .today, now: now, calendar: calendar).count == 1)
        #expect(UsageStatsLogic.records(records, in: .thisWeek, now: now, calendar: calendar).count == 2)
        #expect(UsageStatsLogic.records(records, in: .lastWeek, now: now, calendar: calendar).count == 1)
        #expect(UsageStatsLogic.records(records, in: .thisMonth, now: now, calendar: calendar).count == 3)
        #expect(UsageStatsLogic.records(records, in: .lastMonth, now: now, calendar: calendar).count == 1)
        #expect(UsageStatsLogic.records(records, in: .allTime, now: now, calendar: calendar).count == 4)
    }

    @Test("полночь принадлежит начинающемуся дню, а не заканчивающемуся")
    func midnightBelongsToTheStartingDay() {
        let records = [record(date(2026, 8, 12, 0), words: 3)]

        #expect(UsageStatsLogic.records(records, in: .today, now: now, calendar: calendar).count == 1)
        // Ровно полночь 12-го не должна попасть в 11-е — иначе одна диктовка учтётся дважды.
        let yesterday = date(2026, 8, 11)
        #expect(UsageStatsLogic.records(records, in: .today, now: yesterday, calendar: calendar).isEmpty)
    }

    // MARK: - Итоги

    @Test("итоги: слова и запуски суммируются по записям периода")
    func totalsSumWordsAndSessions() {
        let records = [
            record(date(2026, 8, 12, 9), words: 10, duration: 60),
            record(date(2026, 8, 11, 9), words: 20, duration: 60),
            record(date(2026, 8, 3, 9), words: 100, duration: 60)
        ]

        let stats = UsageStatsLogic.stats(records: records, period: .thisWeek, now: now, calendar: calendar)

        #expect(stats.sessions == 2)
        #expect(stats.words == 30)
    }

    @Test("пустой период даёт нули и прочерк вместо скорости")
    func emptyPeriodIsZero() {
        let stats = UsageStatsLogic.stats(records: [], period: .thisWeek, now: now, calendar: calendar)

        #expect(stats.sessions == 0)
        #expect(stats.words == 0)
        #expect(stats.averageWordsPerMinute == nil)
        #expect(stats.hasChartData == false)
    }

    // MARK: - Скорость

    @Test("скорость взвешена по времени, а не усреднена по записям")
    func speedIsWeightedByDuration() {
        // 30 слов за 30 c (60 WPM) и 10 слов за 30 c (20 WPM): взвешенно — 40 слов за минуту.
        let records = [
            record(date(2026, 8, 12, 9), words: 30, duration: 30),
            record(date(2026, 8, 12, 10), words: 10, duration: 30)
        ]

        let speed = UsageStatsLogic.averageWordsPerMinute(records)

        #expect(speed != nil)
        #expect(abs((speed ?? 0) - 40) < 0.001)
    }

    @Test("записи без длительности в скорость не входят — ни временем, ни словами")
    func recordsWithoutDurationAreExcludedFromSpeed() {
        let records = [
            record(date(2026, 8, 12, 9), words: 60, duration: 60),
            record(date(2026, 8, 12, 10), words: 900, duration: nil)
        ]

        let speed = UsageStatsLogic.averageWordsPerMinute(records)

        #expect(abs((speed ?? 0) - 60) < 0.001)
    }

    @Test("нулевая и отрицательная длительность не даёт деления на ноль")
    func nonPositiveDurationIsIgnored() {
        let records = [
            record(date(2026, 8, 12, 9), words: 5, duration: 0),
            record(date(2026, 8, 12, 10), words: 5, duration: -3)
        ]

        #expect(UsageStatsLogic.averageWordsPerMinute(records) == nil)
    }

    // MARK: - График по дням

    @Test("дни идут подряд, включая те, когда не диктовали")
    func chartFillsGapsWithZeroes() {
        let records = [
            record(date(2026, 8, 10, 9), words: 10, duration: 30),
            record(date(2026, 8, 12, 9), words: 5, duration: 30)
        ]

        let stats = UsageStatsLogic.stats(records: records, period: .thisWeek, now: now, calendar: calendar)

        // Понедельник 10-е … среда 12-е: правый край не уходит в будущее.
        #expect(stats.days.count == 3)
        #expect(stats.days.map(\.words) == [10, 0, 5])
        #expect(stats.days.map(\.sessions) == [1, 0, 1])
        #expect(stats.days.first?.day == date(2026, 8, 10, 0))
        #expect(stats.days.last?.day == date(2026, 8, 12, 0))
    }

    @Test("прошлая неделя рисуется целиком — семь дней")
    func pastPeriodIsShownWhole() {
        let stats = UsageStatsLogic.stats(
            records: [record(date(2026, 8, 5, 9), words: 4, duration: 20)],
            period: .lastWeek,
            now: now,
            calendar: calendar
        )

        #expect(stats.days.count == 7)
        #expect(stats.days.first?.day == date(2026, 8, 3, 0))
        #expect(stats.days.last?.day == date(2026, 8, 9, 0))
    }

    @Test("несколько записей за один день складываются в один столбик")
    func sameDayRecordsMergeIntoOneBar() {
        let records = [
            record(date(2026, 8, 12, 9), words: 3, duration: 10),
            record(date(2026, 8, 12, 18), words: 7, duration: 10)
        ]

        let stats = UsageStatsLogic.stats(records: records, period: .today, now: now, calendar: calendar)

        #expect(stats.days.count == 1)
        #expect(stats.days.first?.words == 10)
        #expect(stats.days.first?.sessions == 2)
    }

    @Test("за всё время график ограничен окном, а итоги — нет")
    func allTimeChartIsWindowedButTotalsAreNot() {
        let records = [
            record(date(2025, 1, 1, 9), words: 100, duration: 60),
            record(date(2026, 8, 12, 9), words: 7, duration: 60)
        ]

        let stats = UsageStatsLogic.stats(records: records, period: .allTime, now: now, calendar: calendar)

        #expect(stats.words == 107)
        #expect(stats.sessions == 2)
        #expect(stats.days.count == UsageStatsLogic.allTimeChartWindowDays)
        #expect(stats.days.last?.day == date(2026, 8, 12, 0))
    }

    @Test("за всё время без записей графика нет")
    func allTimeWithoutRecordsHasNoChart() {
        let stats = UsageStatsLogic.stats(records: [], period: .allTime, now: now, calendar: calendar)

        #expect(stats.days.isEmpty)
        #expect(stats.hasChartData == false)
    }

    @Test("ряд из одних нулей графиком не считается")
    func allZeroDaysIsNotChartData() {
        let stats = UsageStatsLogic.stats(records: [], period: .lastWeek, now: now, calendar: calendar)

        #expect(stats.days.count == 7)
        #expect(stats.hasChartData == false)
    }

    // MARK: - Подписи

    @Test("скорость без измеренных записей показывается прочерком")
    func speedCopyFallsBackToDash() {
        #expect(HomeCopy.speed(nil) == "—")
        #expect(HomeCopy.speed(0) == "—")
        #expect(HomeCopy.speed(41.6) == "42")
        #expect(HomeCopy.speedCaption(nil) == "not measured yet")
        #expect(HomeCopy.speedCaption(50) == "words per minute")
    }

    @Test("периоды перечислены от короткого к длинному, «за всё время» последним")
    func periodOrder() {
        #expect(StatsPeriod.allCases == [.today, .thisWeek, .lastWeek, .thisMonth, .lastMonth, .allTime])
        #expect(StatsPeriod.allCases.map(\.title).allSatisfy { !$0.isEmpty })
    }
}
