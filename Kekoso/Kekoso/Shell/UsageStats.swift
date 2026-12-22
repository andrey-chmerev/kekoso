//
//  UsageStats.swift
//  Kekoso
//

import Foundation

/// Период, за который считается статистика на главной.
///
/// Порядок кейсов задаёт порядок в выпадающем списке: сначала короткие отрезки, потом длинные,
/// «за всё время» — последним. Так человек читает список как шкалу, а не как набор вариантов.
nonisolated enum StatsPeriod: String, CaseIterable, Identifiable, Sendable {
    case today, thisWeek, lastWeek, thisMonth, lastMonth, allTime

    var id: String { rawValue }

    /// Подпись в выпадающем списке.
    var title: String {
        switch self {
        case .today: return Localized.text("Today")
        case .thisWeek: return Localized.text("This week")
        case .lastWeek: return Localized.text("Last week")
        case .thisMonth: return Localized.text("This month")
        case .lastMonth: return Localized.text("Last month")
        case .allTime: return Localized.text("All time")
        }
    }

    /// Границы периода: `[start, end)`. `nil` — границ нет, считаем всю историю.
    ///
    /// Календарь передаётся снаружи (а не берётся `.current` внутри), потому что начало недели
    /// и часовой пояс — это данные, а не константы: «текущая неделя» у человека с воскресеньем
    /// как первым днём начинается не там, где у человека с понедельником.
    func interval(now: Date, calendar: Calendar) -> DateInterval? {
        switch self {
        case .allTime:
            return nil
        case .today:
            let start = calendar.startOfDay(for: now)
            return DateInterval(start: start, duration: 86_400)
        case .thisWeek:
            return calendar.dateInterval(of: .weekOfYear, for: now)
        case .lastWeek:
            guard let shifted = calendar.date(byAdding: .weekOfYear, value: -1, to: now) else { return nil }
            return calendar.dateInterval(of: .weekOfYear, for: shifted)
        case .thisMonth:
            return calendar.dateInterval(of: .month, for: now)
        case .lastMonth:
            guard let shifted = calendar.date(byAdding: .month, value: -1, to: now) else { return nil }
            return calendar.dateInterval(of: .month, for: shifted)
        }
    }
}

/// Один день на графике.
struct UsageDay: Identifiable, Equatable, Sendable {
    /// Начало дня — им же день и опознаётся.
    let day: Date
    let words: Int
    let sessions: Int

    var id: Date { day }
}

/// Итоги за период плюс разбивка по дням для графика.
struct UsageStats: Equatable, Sendable {
    /// Сколько раз диктовали (запуски в штуках).
    let sessions: Int

    /// Сколько слов продиктовано.
    let words: Int

    /// Средняя скорость речи, слов в минуту. `nil` — считать не из чего: ни у одной записи
    /// периода нет длительности (такие записи остались от версий до её появления).
    let averageWordsPerMinute: Double?

    /// Дни периода по порядку, включая пустые: провал в середине недели — это тоже факт,
    /// и график без него врёт.
    let days: [UsageDay]

    static let empty = UsageStats(sessions: 0, words: 0, averageWordsPerMinute: nil, days: [])

    /// Есть ли что рисовать. Ряд из одних нулей — не график, а обманка: осей нет, столбиков нет,
    /// а место занято.
    var hasChartData: Bool {
        days.contains { $0.words > 0 }
    }
}

/// Подсчёт статистики использования. Отдельно от View, потому что проверять «сколько слов за
/// прошлый месяц» на живом интерфейсе пришлось бы голосом и ожиданием месяца.
nonisolated enum UsageStatsLogic {
    /// Сколько последних дней показывать на графике за всё время. Без окна график за годы
    /// использования превращается в частокол из волосков — итоги в блоках остаются полными,
    /// урезается только картинка.
    static let allTimeChartWindowDays = 30

    /// Слова в тексте: любые непробельные группы. Считаем по пробелам, а не по языковым
    /// правилам, потому что WPM во всех продуктах диктовки считают именно так, и цифру
    /// человек будет сравнивать с чужими.
    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    /// Записи, попавшие в период. Граница слева включена, справа — нет: полночь принадлежит
    /// начинающемуся дню, иначе одна и та же диктовка попала бы в два периода.
    static func records(
        _ records: [TranscriptRecord],
        in period: StatsPeriod,
        now: Date,
        calendar: Calendar
    ) -> [TranscriptRecord] {
        guard let interval = period.interval(now: now, calendar: calendar) else { return records }
        return records.filter { $0.date >= interval.start && $0.date < interval.end }
    }

    /// Итоги и разбивка по дням за выбранный период.
    static func stats(
        records: [TranscriptRecord],
        period: StatsPeriod,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> UsageStats {
        let selected = Self.records(records, in: period, now: now, calendar: calendar)
        guard !selected.isEmpty else {
            return UsageStats(
                sessions: 0,
                words: 0,
                averageWordsPerMinute: nil,
                days: chartDays(for: [], period: period, now: now, calendar: calendar)
            )
        }

        let words = selected.reduce(0) { $0 + wordCount($1.text) }

        return UsageStats(
            sessions: selected.count,
            words: words,
            averageWordsPerMinute: averageWordsPerMinute(selected),
            days: chartDays(for: selected, period: period, now: now, calendar: calendar)
        )
    }

    /// Средняя скорость по периоду: суммарные слова ÷ суммарные минуты.
    ///
    /// Именно взвешенно, а не «среднее из средних»: коротким репликам иначе достаётся тот же
    /// вес, что минутному монологу, и одно «да» на полсекунды задирает скорость до сотен WPM.
    /// Записи без длительности исключаются целиком — вместе со своими словами, иначе их слова
    /// делились бы на чужое время.
    static func averageWordsPerMinute(_ records: [TranscriptRecord]) -> Double? {
        var totalWords = 0
        var totalSeconds: TimeInterval = 0

        for record in records {
            guard let duration = record.duration, duration > 0 else { continue }
            totalWords += wordCount(record.text)
            totalSeconds += duration
        }

        guard totalSeconds > 0 else { return nil }
        return Double(totalWords) / (totalSeconds / 60)
    }

    /// Дни для графика: непрерывный ряд от начала до конца окна, с нулями там, где не диктовали.
    ///
    /// Правый край не уходит в будущее: у «текущей недели» календарный конец — воскресенье,
    /// но рисовать четыре пустых столбика вперёд значит показывать провал там, где ещё просто
    /// не наступило.
    private static func chartDays(
        for records: [TranscriptRecord],
        period: StatsPeriod,
        now: Date,
        calendar: Calendar
    ) -> [UsageDay] {
        guard let window = chartWindow(records: records, period: period, now: now, calendar: calendar) else {
            return []
        }

        var totals: [Date: (words: Int, sessions: Int)] = [:]
        for record in records {
            let day = calendar.startOfDay(for: record.date)
            let current = totals[day] ?? (0, 0)
            totals[day] = (current.words + wordCount(record.text), current.sessions + 1)
        }

        var days: [UsageDay] = []
        var cursor = window.first
        while cursor <= window.last {
            let bucket = totals[cursor] ?? (0, 0)
            days.append(UsageDay(day: cursor, words: bucket.words, sessions: bucket.sessions))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
            cursor = next
        }
        return days
    }

    /// Первый и последний день графика. `nil` — окна нет (за всё время без единой записи).
    private static func chartWindow(
        records: [TranscriptRecord],
        period: StatsPeriod,
        now: Date,
        calendar: Calendar
    ) -> (first: Date, last: Date)? {
        let today = calendar.startOfDay(for: now)

        guard let interval = period.interval(now: now, calendar: calendar) else {
            // За всё время: от первой записи, но не глубже окна.
            guard let earliest = records.map(\.date).min() else { return nil }
            let firstRecordDay = calendar.startOfDay(for: earliest)
            let windowStart = calendar.date(
                byAdding: .day,
                value: -(allTimeChartWindowDays - 1),
                to: today
            ) ?? firstRecordDay
            return (first: max(firstRecordDay, windowStart), last: max(today, firstRecordDay))
        }

        let first = calendar.startOfDay(for: interval.start)
        // Конец интервала — полночь следующего дня, поэтому последний день окна на день раньше.
        let intervalLastDay = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: interval.end))
            ?? first
        let last = min(intervalLastDay, max(today, first))
        return (first: first, last: max(first, last))
    }
}
