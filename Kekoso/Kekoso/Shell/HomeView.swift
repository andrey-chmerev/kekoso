//
//  HomeView.swift
//  Kekoso
//

import AppKit
import Charts
import SwiftUI

/// Подписи и форматирование главной. Отдельно от View, чтобы «сколько слов» и «какая скорость»
/// проверялись тестами, а не глазами.
nonisolated enum HomeCopy {
    static var title: String { Localized.text("Home") }
    static var chartTitle: String { Localized.text("Words per day") }

    /// Подпись под графиком за всё время: окно графика короче итогов, и об этом надо сказать,
    /// иначе цифра в блоке и картинка под ним выглядят как противоречие.
    static var allTimeChartCaption: String {
        Localized.text("Last \(UsageStatsLogic.allTimeChartWindowDays) days")
    }

    static var emptyChart: String { Localized.text("Nothing dictated in this period.") }

    /// Число с разделителями разрядов: «12 480» читается, «12480» — считается.
    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(Localized.locale))
    }

    /// Средняя скорость. `nil` (нет записей с длительностью) — прочерк: «0 WPM» был бы неправдой.
    static func speed(_ wordsPerMinute: Double?) -> String {
        guard let wordsPerMinute, wordsPerMinute > 0 else { return "—" }
        return number(Int(wordsPerMinute.rounded()))
    }

    /// Подпись к скорости: единицы измерения под цифрой, а не в ней.
    static func speedCaption(_ wordsPerMinute: Double?) -> String {
        wordsPerMinute == nil
            ? Localized.text("not measured yet")
            : Localized.text("words per minute")
    }
}

/// Раздел Home: итоги за выбранный период и график по дням.
///
/// История читается с диска при создании раздела (до первого кадра, см. `init`) и при
/// возвращении приложения в активное состояние: окно живёт сутками, а диктуют мимо него,
/// и вчерашние цифры на сегодняшнем экране — это тихая ложь.
struct HomeView: View {
    /// Чтение истории. Инжектируется, чтобы превью и тесты не ходили на диск.
    let load: () -> [TranscriptRecord]

    /// Сохранение выбранного периода. Инжектируется, чтобы превью не писало в настройки.
    let persistPeriod: (StatsPeriod) -> Void

    @State private var records: [TranscriptRecord] = []
    @State private var period: StatsPeriod

    init(
        load: @escaping () -> [TranscriptRecord] = { (try? TranscriptHistory().readAll()) ?? [] },
        initialPeriod: StatsPeriod = AppPreferences().statsPeriod,
        persistPeriod: @escaping (StatsPeriod) -> Void = { period in
            var preferences = AppPreferences()
            preferences.statsPeriod = period
        }
    ) {
        self.load = load
        self.persistPeriod = persistPeriod
        _period = State(initialValue: initialPeriod)
        // История читается здесь, а не в `.task`: `.task` выполняется после первого кадра, и
        // раздел успевал показать честные нули («0 words dictated», «Nothing dictated in this
        // period») за мгновение до настоящих цифр. Мигание нулями читается как поломка —
        // человек видит чужой экран и только потом свой. Чтение маленького JSON занимает
        // доли миллисекунды, и держать его на пути первой отрисовки дешевле, чем врать кадром.
        _records = State(initialValue: load())
    }

    var body: some View {
        ScrollView {
            HomeContent(
                stats: UsageStatsLogic.stats(records: records, period: period),
                period: $period
            )
        }
        .onChange(of: period) { _, newValue in persistPeriod(newValue) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            records = load()
        }
    }
}

/// Содержимое главной без работы с диском, настройками и прокрутки: получает уже посчитанные
/// итоги и только раскладывает их.
///
/// Отделено от `HomeView` не ради красоты, а ради проверяемости: раскладку с любыми цифрами
/// (месяц данных, один день, пусто) видно сразу — не дожидаясь `.task`, который читает диск и
/// в статичном рендере (превью, снимок) не выполняется вовсе.
struct HomeContent: View {
    let stats: UsageStats

    @Binding var period: StatsPeriod

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            totals
            chartCard
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Шапка

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(HomeCopy.title)
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(KekosoTheme.textPrimary)

            Spacer()

            Picker("Period", selection: $period) {
                ForEach(StatsPeriod.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 150)
        }
    }

    // MARK: - Итоги

    private var totals: some View {
        HStack(spacing: 14) {
            metricTile(
                title: "Words",
                value: HomeCopy.number(stats.words),
                caption: stats.words == 1
                    ? Localized.text("word dictated")
                    : Localized.text("words dictated"),
                symbol: "text.word.spacing"
            )
            metricTile(
                title: "Dictations",
                value: HomeCopy.number(stats.sessions),
                caption: stats.sessions == 1
                    ? Localized.text("time you spoke")
                    : Localized.text("times you spoke"),
                symbol: "mic"
            )
            metricTile(
                title: "Speed",
                value: HomeCopy.speed(stats.averageWordsPerMinute),
                caption: HomeCopy.speedCaption(stats.averageWordsPerMinute),
                symbol: "speedometer"
            )
        }
    }

    /// Блок итога: крупная цифра градиентом иконки — это то, за чем человек пришёл.
    /// `title` — ключ каталога (литерал с места вызова), `value` и `caption` — готовые
    /// строки: первая — отформатированное число, вторая уже переведена в `HomeCopy`.
    private func metricTile(
        title: LocalizedStringKey,
        value: String,
        caption: String,
        symbol: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(KekosoTheme.textSecondary)

            Text(value)
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .foregroundStyle(KekosoTheme.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())

            Text(caption)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textTertiary)
                .lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    // MARK: - График

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(HomeCopy.chartTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(KekosoTheme.textPrimary)
                Spacer()
                Text(period == .allTime ? HomeCopy.allTimeChartCaption : period.title)
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textSecondary)
            }

            if stats.hasChartData {
                chart(stats.days)
            } else {
                emptyChart
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    private func chart(_ days: [UsageDay]) -> some View {
        Chart(days) { day in
            BarMark(
                x: .value("Day", day.day, unit: .day),
                y: .value("Words", day.words),
                width: .fixed(barWidth(days.count))
            )
            .foregroundStyle(KekosoTheme.accentVertical)
            .cornerRadius(4)
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine()
                    .foregroundStyle(KekosoTheme.chartGrid)
                AxisTick()
                    .foregroundStyle(KekosoTheme.chartGrid)
                AxisValueLabel {
                    if let words = value.as(Int.self) {
                        Text(HomeCopy.number(words))
                            .font(.system(size: 10))
                    }
                }
                .foregroundStyle(KekosoTheme.textSecondary)
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: xAxisStride(days.count))) { value in
                AxisGridLine()
                    .foregroundStyle(KekosoTheme.chartGrid)
                AxisTick()
                    .foregroundStyle(KekosoTheme.chartGrid)
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(date, format: days.count <= 8 ? .dateTime.weekday(.abbreviated) : .dateTime.day())
                            .font(.system(size: 10))
                    }
                }
                .foregroundStyle(KekosoTheme.textSecondary)
            }
        }
        .frame(height: 190)
    }

    /// Ширина столбика. Задана явно, потому что автоматическая делит всю ширину графика на
    /// число дней: за «сегодня» один столбик растянулся бы на всю карточку и читался бы как
    /// залитый фон, а не как значение.
    private func barWidth(_ dayCount: Int) -> CGFloat {
        switch dayCount {
        case ..<4: return 46
        case ..<9: return 34
        case ..<17: return 22
        default: return 14
        }
    }

    /// Через сколько дней ставить подпись на оси. У месяца 31 подпись не влезает — они
    /// накладываются друг на друга и перестают читаться вовсе.
    private func xAxisStride(_ dayCount: Int) -> Int {
        switch dayCount {
        case ..<9: return 1
        case ..<17: return 2
        default: return 4
        }
    }

    private var emptyChart: some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.bar")
                .font(.system(size: 22))
                .foregroundStyle(KekosoTheme.textTertiary)
            Text(HomeCopy.emptyChart)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 190)
    }

}

#Preview("Home — есть статистика") {
    HomeView(
        load: {
            (0..<40).map { index in
                TranscriptRecord(
                    date: Date().addingTimeInterval(-Double(index) * 9_000),
                    text: String(repeating: "слово ", count: 8 + index % 17),
                    outcome: .delivered,
                    targetApplication: "Slack",
                    duration: 6 + Double(index % 5)
                )
            }
        },
        initialPeriod: .thisWeek,
        persistPeriod: { _ in }
    )
    .frame(width: 900, height: 760)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Home — раскладка без данных") {
    ScrollView {
        HomeContent(stats: .empty, period: .constant(.thisMonth))
    }
    .frame(width: 880, height: 760)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Home — пусто") {
    HomeView(
        load: { [] },
        initialPeriod: .today,
        persistPeriod: { _ in }
    )
    .frame(width: 900, height: 700)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
