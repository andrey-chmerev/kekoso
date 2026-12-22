//
//  MCPVocabularyBatchTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// Пакетность словаря: `vocabulary_add` и `vocabulary_remove` принимают список правил, а не
/// одно правило за вызов, — и удаление пачки требует **одного** решения человека, а не одного
/// на слово.
///
/// Одиночного варианта у обоих инструментов нет намеренно: одно правило — это список из
/// одного. Две формы одного действия разошлись бы в поведении на краях (что считать успехом,
/// если одно правило прошло, а второе нет), и агенту пришлось бы выбирать между ними без
/// всякой пользы для человека.
@Suite("Словарь через MCP — пачкой")
struct MCPVocabularyBatchTests {
    private let clientInfo = MCPClientInfo(name: "claude-code", version: "1.0")

    private func makeRequest(tool: String, arguments: MCPValue) -> MCPWireRequest {
        MCPWireRequest(clientInfo: clientInfo, tool: tool, arguments: arguments, requestID: "req-1")
    }

    private func rules(_ pairs: [(String, String)]) -> MCPValue {
        .object(["rules": .array(pairs.map { .object(["word": .string($0.0), "replacement": .string($0.1)]) })])
    }

    // MARK: - vocabulary_add

    @Test("одним вызовом заводится вся пачка правил")
    func addAppliesEveryRuleInOneCall() async throws {
        let vocabulary = MCPLibraryToolsFakeVocabularyEditor()
        let tools = MCPLibraryTools(vocabulary: vocabulary, modelStore: MCPLibraryToolsFakeModelStore())

        let outcome = await tools.run(
            makeRequest(tool: "vocabulary_add", arguments: rules([
                ("оргтехника", "оргтехника"), ("оргтехники", "оргтехники"), ("ресепшн", "ресепшен")
            ])),
            progress: { _ in }
        )

        guard case .text(_, let structured) = outcome,
              case .array(let results)? = structured?["results"] else {
            Issue.record("ожидался структурированный список исходов, получено \(outcome)")
            return
        }
        #expect(results.count == 3)
        #expect(results.compactMap { $0["word"]?.string } == ["оргтехника", "оргтехники", "ресепшн"])
        #expect(results.allSatisfy { $0["outcome"]?.string == "added" })
    }

    @Test("правило, у которого нечего искать, пропускается — остальные из пачки проходят")
    func addSkipsUnusableRuleWithoutStoppingTheBatch() async throws {
        let vocabulary = SelectivelySkippingVocabularyEditor(skipping: "   ")
        let tools = MCPLibraryTools(vocabulary: vocabulary, modelStore: MCPLibraryToolsFakeModelStore())

        let outcome = await tools.run(
            makeRequest(tool: "vocabulary_add", arguments: rules([("ресепшн", "ресепшен"), ("   ", "х")])),
            progress: { _ in }
        )

        guard case .text(_, let structured) = outcome,
              case .array(let results)? = structured?["results"] else {
            Issue.record("пропуск одного правила не должен превращать весь вызов в ошибку")
            return
        }
        #expect(results.compactMap { $0["outcome"]?.string } == ["added", "skipped"])
    }

    @Test("пустой список правил — ошибка, а не тихий успех над ничем")
    func addRejectsEmptyBatch() async throws {
        let tools = MCPLibraryTools(
            vocabulary: MCPLibraryToolsFakeVocabularyEditor(),
            modelStore: MCPLibraryToolsFakeModelStore()
        )

        let outcome = await tools.run(
            makeRequest(tool: "vocabulary_add", arguments: .object(["rules": .array([])])),
            progress: { _ in }
        )

        guard case .failed = outcome else {
            Issue.record("пустая пачка обязана быть ошибкой, получено \(outcome)")
            return
        }
    }

    @Test("на пачку изменений уходит одно уведомление, а не по одному на правило")
    func batchDeliversASingleNotice() async throws {
        let notice = SpyVocabularyChangeNotifier()
        let tools = MCPLibraryTools(
            vocabulary: MCPLibraryToolsFakeVocabularyEditor(),
            modelStore: MCPLibraryToolsFakeModelStore(),
            vocabularyChangeNotice: notice
        )

        _ = await tools.run(
            makeRequest(tool: "vocabulary_add", arguments: rules([("а", "б"), ("в", "г"), ("д", "е")])),
            progress: { _ in }
        )

        #expect(notice.delivered.count == 1, "три всплывающих уведомления подряд человек читает как поломку")
        #expect(notice.delivered.first?.contains("3") == true)
    }

    // MARK: - vocabulary_remove

    @Test("удаление пачки — одна заявка и одно решение человека")
    func removeAsksOnceForTheWholeBatch() throws {
        let vocabulary = MCPLibraryToolsFakeVocabularyEditor()
        vocabulary.entriesToReturn = ["один", "два", "три"].map { VocabularyEntry(word: $0, replacement: "x") }
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: MCPLibraryToolsFakeModelStore())

        let (id, summary) = queue.submitVocabularyRemoval(words: ["один", "два", "три"])

        #expect(queue.pendingConfirmations.count == 1, "пачка обязана быть одной заявкой")
        #expect(queue.status(of: id) == .pending)
        // Каждое правило названо: «удалить 3 правила» не даёт заметить среди них лишнее.
        for word in ["один", "два", "три"] {
            #expect(summary.contains(word))
        }
    }

    @Test("повторный вызов с тем же набором слов не заводит вторую заявку")
    func sameBatchIsDeduplicated() throws {
        let vocabulary = MCPLibraryToolsFakeVocabularyEditor()
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: MCPLibraryToolsFakeModelStore())

        let (firstID, _) = queue.submitVocabularyRemoval(words: ["один", "два"])
        // Порядок слов значения не имеет — набор тот же.
        let (secondID, _) = queue.submitVocabularyRemoval(words: ["два", "один"])

        #expect(firstID == secondID)
        #expect(queue.pendingConfirmations.count == 1)
    }

    @Test("набор с добавленным словом — другая заявка: человек согласился на прочитанный список")
    func differentBatchIsADifferentRequest() throws {
        let vocabulary = MCPLibraryToolsFakeVocabularyEditor()
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: MCPLibraryToolsFakeModelStore())

        let (firstID, _) = queue.submitVocabularyRemoval(words: ["один"])
        let (secondID, _) = queue.submitVocabularyRemoval(words: ["один", "два"])

        #expect(firstID != secondID)
    }

    @Test("одно подтверждение удаляет всю пачку")
    func confirmationRemovesEveryWord() throws {
        let vocabulary = RecordingVocabularyEditor()
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: MCPLibraryToolsFakeModelStore())

        let (id, _) = queue.submitVocabularyRemoval(words: ["один", "два", "три"])
        #expect(vocabulary.removed.isEmpty, "до решения человека не удаляется ничего")

        try queue.confirm(id: id)

        #expect(vocabulary.removed == ["один", "два", "три"])
    }

    @Test("пустой список слов отклоняется до заявки")
    func removeRejectsEmptyBatch() async throws {
        let queue = MCPConfirmationQueue(
            vocabulary: MCPLibraryToolsFakeVocabularyEditor(),
            modelStore: MCPLibraryToolsFakeModelStore()
        )
        let tools = MCPDestructiveTools(queue: queue)

        let outcome = await tools.run(
            makeRequest(tool: "vocabulary_remove", arguments: .object(["words": .array([])])),
            progress: { _ in }
        )

        guard case .failed = outcome else {
            Issue.record("пустая пачка обязана быть ошибкой, получено \(outcome)")
            return
        }
        #expect(queue.pendingConfirmations.isEmpty)
    }
}

/// Пропускает ровно одно заранее названное искомое — чтобы проверить, что неудача одного
/// правила не отменяет остальные из той же пачки.
@MainActor
private final class SelectivelySkippingVocabularyEditor: VocabularyEditing {
    private let skipping: String

    init(skipping: String) {
        self.skipping = skipping
    }

    func add(word: String, replacement: String) throws -> VocabularyMergeOutcome {
        guard word != skipping else {
            return VocabularyLogic.MergeOutcome(
                entries: [], added: 0, updated: 0, unchanged: 0,
                skipped: [VocabularyLogic.SkippedRow(line: 1, reason: "empty word")]
            )
        }
        return VocabularyLogic.MergeOutcome(
            entries: [VocabularyEntry(word: word, replacement: replacement)],
            added: 1, updated: 0, unchanged: 0, skipped: []
        )
    }

    func remove(word: String) throws {}
    func list() throws -> [VocabularyEntry] { [] }
}

/// Запоминает порядок удалений — единственное, что нужно проверить о подтверждении пачки.
@MainActor
private final class RecordingVocabularyEditor: VocabularyEditing {
    private(set) var removed: [String] = []

    func add(word: String, replacement: String) throws -> VocabularyMergeOutcome {
        VocabularyLogic.MergeOutcome(entries: [], added: 1, updated: 0, unchanged: 0, skipped: [])
    }

    func remove(word: String) throws { removed.append(word) }
    func list() throws -> [VocabularyEntry] { [] }
}
