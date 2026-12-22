//
//  HistoryView.swift
//  Kekoso
//

import AppKit
import SwiftUI

/// Правила раздела History.
///
/// Раздел существует ради одного сценария: вставка не удалась, и человек пришёл сюда за
/// своим текстом. Поэтому неудачные записи обязаны быть видны сразу — если они выглядят как
/// остальные, человеку приходится вспоминать, что именно он говорил, а это ровно то, чего
/// история должна была избавить.
nonisolated enum HistoryLogic {
    /// Записи в обратном хронологическом порядке — свежее сверху.
    static func sorted(_ records: [TranscriptRecord]) -> [TranscriptRecord] {
        records.sorted { $0.date > $1.date }
    }

    /// Нужно ли выделить запись как непоставленную.
    static func isFailed(_ record: TranscriptRecord) -> Bool {
        if case .notDelivered = record.outcome { return true }
        return false
    }

    /// Тон исхода записи — единственное место, которое решает, что провал красится
    /// тревогой, а остальные исходы нейтральным второстепенным текстом. Вьюха только
    /// подставляет токен через `KekosoTheme.color(for:)`, поэтому решение проверяется тестом,
    /// а не живёт условием прямо в `.foregroundStyle`.
    static func tone(for record: TranscriptRecord) -> KekosoTheme.SemanticTone {
        isFailed(record) ? .warning : .secondary
    }

    /// Короткая подпись исхода.
    static func outcomeLabel(_ outcome: TranscriptDeliveryOutcome) -> String {
        switch outcome {
        case .delivered:
            return Localized.text("Pasted")
        case .pending:
            return Localized.text("In progress")
        case .notDelivered:
            return Localized.text("Not pasted")
        }
    }

    /// Развёрнутая причина неудачи. `nil` — причины нет.
    static func failureReason(_ outcome: TranscriptDeliveryOutcome) -> String? {
        guard case .notDelivered(let reason) = outcome else { return nil }
        return reason
    }

    /// Подпись записи о переводе (R20): какая модель перевела текст или что перевод не удался.
    /// `nil` — перевод не запрашивался вовсе, подписывать нечего. Живёт в строке записи, а не
    /// внутри раскрытия оригинала (REV-58): у неудачного перевода `originalText == nil` —
    /// вставлен сам оригинал, раскрывать нечего, — и подпись внутри раскрытия никто бы не увидел.
    static func translationLabel(_ trace: TranslationTrace?) -> String? {
        guard let trace else { return nil }
        guard trace.failureReason == nil, let modelID = trace.modelID else {
            return Localized.text("Translation failed — original inserted")
        }
        return Localized.text("Translated with \(modelID)")
    }

    /// Текст пустого раздела. Пустой экран человек читает как поломку, поэтому объясняем,
    /// что он тут увидит и когда.
    static var emptyStateTitle: String { Localized.text("Nothing dictated yet") }
    static var emptyStateExplanation: String {
        Localized.text("""
            Everything you dictate shows up here — including anything Kekoso couldn’t paste, \
            so your words are never lost.
            """)
    }

    /// Подпись даты записи.
    static func dateText(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        // Локаль интерфейса, а не `en_US_POSIX`, и шаблон вместо жёсткого формата: порядок
        // частей даты и вид времени решает локаль (в США — «Aug 30, 9:41 PM», в Германии —
        // «30. Aug., 21:41»), и переписывать эти правила самим значило бы показывать
        // человеку дату в чужом ему виде.
        let formatter = DateFormatter()
        formatter.locale = Localized.locale
        let template = calendar.isDate(date, inSameDayAs: now) ? "jmm" : "dMMMjmm"
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}

/// Раздел History: список расшифровок с исходом доставки.
struct HistoryView: View {
    /// Чтение истории. Инжектируется, чтобы превью и тесты не ходили на диск.
    let load: () -> [TranscriptRecord]

    /// Удаление записи с диска.
    let delete: (UUID) -> Void

    @State private var records: [TranscriptRecord] = []

    init(
        load: @escaping () -> [TranscriptRecord] = { (try? TranscriptHistory().readAll()) ?? [] },
        delete: @escaping (UUID) -> Void = { id in try? TranscriptHistory().remove(id: id) }
    ) {
        self.load = load
        self.delete = delete
        // Чтение — здесь, а не в `.task`: тот выполняется после первого кадра, и раздел
        // успевал мигнуть пустым состоянием («ничего не надиктовано») человеку с полной
        // историей. Пустой экран, показанный до чтения диска, — не состояние, а ложный кадр.
        _records = State(initialValue: HistoryLogic.sorted(load()))
    }

    var body: some View {
        Group {
            if records.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dictationHistoryChanged)) { _ in
            records = HistoryLogic.sorted(load())
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Text("History")
                    .font(.system(size: 26, weight: .bold))
                    .padding(.bottom, 4)

                ForEach(records) { record in
                    row(record)
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 30))
                .foregroundStyle(KekosoTheme.textTertiary)
            Text(HistoryLogic.emptyStateTitle)
                .font(.system(size: 13, weight: .semibold))
            Text(HistoryLogic.emptyStateExplanation)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Провалившаяся запись получает обычный `kekosoBlock()` (без `highlighted: true`) плюс
    /// тонкую обводку токеном `warning`. `highlighted: true` красит рамку акцентным
    /// градиентом бренда — по правилу проекта это значит «выбор или живое состояние», а
    /// провал доставки не то и не другое, а тревога: красить его акцентом было бы неверным
    /// сигналом.
    private func row(_ record: TranscriptRecord) -> some View {
        let failed = HistoryLogic.isFailed(record)
        let tone = KekosoTheme.color(for: HistoryLogic.tone(for: record))

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if failed {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(KekosoTheme.warning)
                        .font(.system(size: 11))
                }
                Text(HistoryLogic.outcomeLabel(record.outcome))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tone)

                if let application = record.targetApplication {
                    Text("· \(application)")
                        .font(.system(size: 11))
                        .foregroundStyle(KekosoTheme.textSecondary)
                }

                Spacer()

                Text(HistoryLogic.dateText(record.date))
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textTertiary)
            }

            if record.rewrite != nil || (record.translation == nil && record.originalText != nil) {
                RewriteHistoryView(record: record)
            } else {
                Text(record.text)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let reason = HistoryLogic.failureReason(record.outcome) {
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let label = HistoryLogic.translationLabel(record.translation) {
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textSecondary)
            }

            // Оригинал скрыт за раскрытием, а не второй вкладкой (research.md, Research
            // Flags [plan]): он существует ради редкого сценария сверки, и держать его
            // свёрнутым по умолчанию не даёт списку истории задваиваться в длине на каждой
            // переведённой записи.
            if record.translation != nil, let original = record.originalText {
                originalDisclosure(original: original)
            }

            HStack(spacing: 10) {
                Button("Copy") { copy(record.text) }
                Button("Delete") { remove(record.id) }
            }
            .controlSize(.small)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
        .overlay {
            if failed {
                RoundedRectangle(cornerRadius: KekosoTheme.blockCornerRadius, style: .continuous)
                    .strokeBorder(KekosoTheme.warning.opacity(0.5), lineWidth: 1)
            }
        }
    }

    /// Раскрытие с текстом до перевода.
    private func originalDisclosure(original: String) -> some View {
        DisclosureGroup("Original") {
            Text(original)
                .font(.system(size: 13))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        .font(.system(size: 12, weight: .medium))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func remove(_ id: UUID) {
        delete(id)
        records.removeAll { $0.id == id }
    }
}

#Preview("History") {
    HistoryView(
        load: {
            [
                TranscriptRecord(
                    date: Date(),
                    text: "Проверка связи, один два три.",
                    outcome: .delivered,
                    targetApplication: "Slack"
                ),
                TranscriptRecord(
                    date: Date().addingTimeInterval(-3600),
                    text: "Этот текст вставить не удалось.",
                    outcome: .notDelivered(reason: "There was no text field to paste into. "
                        + "Your text is saved in History."),
                    targetApplication: "Finder"
                )
            ]
        },
        delete: { _ in }
    )
    .frame(width: 640, height: 520)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("History — пусто") {
    HistoryView(load: { [] }, delete: { _ in })
        .frame(width: 640, height: 520)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}
