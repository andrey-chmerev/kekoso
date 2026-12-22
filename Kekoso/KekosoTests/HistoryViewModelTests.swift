//
//  HistoryViewModelTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты раздела History. Раздел существует ради одного сценария — вставка не удалась, и
/// человек пришёл за своим текстом, — поэтому проверяется прежде всего то, что неудачные
/// записи отличимы от остальных.
@Suite("История (HistoryLogic)")
struct HistoryViewModelTests {
    private func record(
        secondsAgo: TimeInterval,
        text: String,
        outcome: TranscriptDeliveryOutcome
    ) -> TranscriptRecord {
        TranscriptRecord(date: Date().addingTimeInterval(-secondsAgo), text: text, outcome: outcome)
    }

    // MARK: - Порядок

    @Test("свежие записи идут первыми")
    func newestRecordsComeFirst() {
        let records = [
            record(secondsAgo: 3600, text: "час назад", outcome: .delivered),
            record(secondsAgo: 10, text: "только что", outcome: .delivered),
            record(secondsAgo: 86400, text: "вчера", outcome: .delivered)
        ]

        let sorted = HistoryLogic.sorted(records)

        #expect(sorted.map(\.text) == ["только что", "час назад", "вчера"])
    }

    @Test("сортировка пустого списка не падает")
    func sortingAnEmptyListIsSafe() {
        #expect(HistoryLogic.sorted([]).isEmpty)
    }

    // MARK: - Признак неудачи

    @Test("непоставленная запись помечается как неудачная")
    func failedRecordIsFlagged() {
        let failed = record(secondsAgo: 0, text: "текст", outcome: .notDelivered(reason: "no field"))

        #expect(HistoryLogic.isFailed(failed))
    }

    @Test("доставленная и ожидающая записи неудачными не считаются")
    func deliveredAndPendingAreNotFailed() {
        #expect(!HistoryLogic.isFailed(record(secondsAgo: 0, text: "a", outcome: .delivered)))
        #expect(!HistoryLogic.isFailed(record(secondsAgo: 0, text: "b", outcome: .pending)))
    }

    // MARK: - Тон исхода

    /// `SemanticTone` не `Equatable` (и это не повод добавлять конформанс ради одного теста
    /// в файле, который эта задача не трогает) — поэтому сверяем через `if case`, а не `==`.
    @Test("провалившаяся запись красится тоном предупреждения")
    func failedRecordUsesWarningTone() {
        let failed = record(secondsAgo: 0, text: "текст", outcome: .notDelivered(reason: "no field"))

        if case .warning = HistoryLogic.tone(for: failed) {
            // ожидаемый тон
        } else {
            Issue.record("ожидался тон .warning")
        }
    }

    @Test("доставленная и ожидающая записи красятся нейтральным второстепенным тоном")
    func deliveredAndPendingRecordsUseSecondaryTone() {
        let delivered = record(secondsAgo: 0, text: "a", outcome: .delivered)
        let pending = record(secondsAgo: 0, text: "b", outcome: .pending)

        if case .secondary = HistoryLogic.tone(for: delivered) {
            // ожидаемый тон
        } else {
            Issue.record("delivered: ожидался тон .secondary")
        }

        if case .secondary = HistoryLogic.tone(for: pending) {
            // ожидаемый тон
        } else {
            Issue.record("pending: ожидался тон .secondary")
        }
    }

    @Test("у каждого исхода своя подпись")
    func everyOutcomeHasItsOwnLabel() {
        let labels = [
            HistoryLogic.outcomeLabel(.delivered),
            HistoryLogic.outcomeLabel(.pending),
            HistoryLogic.outcomeLabel(.notDelivered(reason: "x"))
        ]

        #expect(Set(labels).count == labels.count)
    }

    @Test("причина неудачи достаётся из записи и показывается человеку")
    func failureReasonIsSurfaced() {
        let reason = "There was no text field to paste into. Your text is saved in History."
        let outcome = TranscriptDeliveryOutcome.notDelivered(reason: reason)

        #expect(HistoryLogic.failureReason(outcome) == reason)
        #expect(HistoryLogic.failureReason(.delivered) == nil)
        #expect(HistoryLogic.failureReason(.pending) == nil)
    }

    // MARK: - Подпись перевода (R20)

    @Test("без трассы перевода подписи нет")
    func translationLabelIsNilWithoutTrace() {
        #expect(HistoryLogic.translationLabel(nil) == nil)
    }

    @Test("успешный перевод называет модель, которая перевела текст")
    func translationLabelNamesModelOnSuccess() throws {
        let trace = TranslationTrace(
            targetLanguage: "en", modelID: "openai/gpt-4o-mini", cost: 0.002, failureReason: nil
        )

        let label = try #require(HistoryLogic.translationLabel(trace))

        #expect(label.contains("openai/gpt-4o-mini"))
    }

    @Test("неудачный перевод объясняет, что вставлен оригинал")
    func translationLabelExplainsFailure() throws {
        let trace = TranslationTrace(targetLanguage: "en", modelID: nil, cost: nil, failureReason: "no credits")

        let label = try #require(HistoryLogic.translationLabel(trace))

        #expect(label.lowercased().contains("failed"))
    }

    /// REV-58: у неудачного перевода `originalText == nil` (вставлен сам оригинал), поэтому подпись
    /// обязана жить в строке записи, а не в раскрытии оригинала, которого у такой записи нет.
    @Test("подпись «перевод не удался» есть у плана без originalText — раскрытие ей не нужно")
    func failedPlanCarriesLabelWithoutOriginalText() throws {
        let plan = TranslationResponseLogic.deliveryPlan(
            original: "привет", targetLanguage: "en", outcome: .failure(.network)
        )

        #expect(plan.originalText == nil)
        let label = try #require(HistoryLogic.translationLabel(plan.trace))
        #expect(label.lowercased().contains("failed"))
    }

    @Test("причина сбоя важнее известной модели: трасса с обоими полями — это провал, не успех")
    func translationLabelFailureWinsOverKnownModel() throws {
        // Ретрай мог узнать модель из первого ответа и провалиться на втором — запись обязана
        // читаться как «вставлен оригинал», иначе человек решит, что текст переведён.
        let trace = TranslationTrace(
            targetLanguage: "en", modelID: "openai/gpt-4o-mini", cost: nil, failureReason: "truncated"
        )

        let label = try #require(HistoryLogic.translationLabel(trace))

        #expect(label.lowercased().contains("failed"))
        #expect(!label.contains("Translated with"))
    }

    // MARK: - Пустое состояние

    @Test("пустая история объясняет, что здесь появится")
    func emptyStateExplainsItself() {
        #expect(!HistoryLogic.emptyStateTitle.isEmpty)
        #expect(HistoryLogic.emptyStateExplanation.contains("couldn’t paste"))
        #expect(HistoryLogic.emptyStateExplanation.contains("never lost"))
    }

    // MARK: - Даты

    /// Длина строки не проверяется числом: формат времени задаёт локаль языка интерфейса —
    /// «21:41» в немецком и «9:41 PM» в английском, — и жёсткая длина ловила бы не ошибку,
    /// а язык машины, на которой идёт прогон.
    @Test("сегодняшняя запись показывает только время, без даты")
    func todayShowsTimeOnly() {
        let now = Date()
        let text = HistoryLogic.dateText(now, now: now)
        let yesterday = HistoryLogic.dateText(now.addingTimeInterval(-86400), now: now)

        #expect(text.contains(":"))
        #expect(text.count < yesterday.count)
    }

    @Test("вчерашняя запись показывает дату, иначе записи разных дней неразличимы")
    func olderRecordsShowTheDate() {
        let now = Date()
        let yesterday = now.addingTimeInterval(-86400)
        let text = HistoryLogic.dateText(yesterday, now: now)

        #expect(text.count > 5)
    }

    // MARK: - Удаление с диска

    @Test("удалённая запись исчезает с диска, а остальные остаются")
    func removalDeletesFromDisk() throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kekoso-history-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let history = TranscriptHistory(fileURL: fileURL)
        let kept = TranscriptRecord(text: "остаётся")
        let removed = TranscriptRecord(text: "удаляется")
        try history.append(kept)
        try history.append(removed)

        try history.remove(id: removed.id)

        let remaining = try history.readAll()
        #expect(remaining.map(\.id) == [kept.id])
    }

    @Test("удаление несуществующей записи не является ошибкой — цель уже достигнута")
    func removingAMissingRecordIsNotAnError() throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kekoso-history-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let history = TranscriptHistory(fileURL: fileURL)
        let kept = TranscriptRecord(text: "остаётся")
        try history.append(kept)

        try history.remove(id: UUID())

        #expect(try history.readAll().count == 1)
    }
}
