//
//  MCPConfirmationQueueTests.swift
//  KekosoTests
//

import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

/// Тесты `MCPConfirmationQueue` и обработчика `MCPDestructiveTools` (R11, AC7, AC8, AC9) —
/// хранилище заявок на разрушительные MCP-инструменты поверх чистой машины состояний
/// `MCPConfirmationLogic` (её собственные границы TTL уже проверены `MCPConfirmationLogicTests`).
///
/// TTL проверяется через подставные часы (`now:` замыкание, мутируемое тестом), а не реальным
/// ожиданием — здесь нет ни одного `sleep`.
@MainActor
@Suite("Очередь подтверждений и разрушающие инструменты MCP (MCPConfirmationQueue)")
struct MCPConfirmationQueueTests {
    private let clientInfo = MCPClientInfo(name: "test-agent", version: "1.0")

    private func makeRequest(tool: String, arguments: MCPValue) -> MCPWireRequest {
        MCPWireRequest(clientInfo: clientInfo, tool: tool, arguments: arguments, requestID: "req-1")
    }

    // Не `private`: используется и из `MCPConfirmationQueueRev21Tests.swift` — новые тесты
    // REV-21 вынесены в отдельный файл-`extension`, чтобы тело этого `struct` не выросло за
    // порог `type_body_length` (см. doc-комментарий у `extension` в том файле).
    func makeModel(identifier: String, sizeBytes: Int64 = 500_000_000) -> ModelDescriptor {
        ModelDescriptor(
            identifier: identifier,
            displayName: "Model \(identifier)",
            directoryName: identifier,
            repoRemotePath: "TestOwner/\(identifier)",
            componentPaths: ["file.bin"],
            approximateTotalSizeBytes: sizeBytes
        )
    }

    // MARK: - AC7 — vocabulary_remove не удаляет правило до подтверждения

    @Test("vocabulary_remove не удаляет правило немедленно, а заявка называет именно его")
    func vocabularyRemoveWaitsForConfirmationAndNamesTheRule() async throws {
        let vocabulary = FakeVocabularyEditor()
        vocabulary.entriesToReturn = [VocabularyEntry(word: "Kekoso", replacement: "Кекосо")]
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: FakeModelStore())
        let tools = MCPDestructiveTools(queue: queue)

        let outcome = await tools.run(
            makeRequest(tool: "vocabulary_remove", arguments: .object(["words": .array(["Kekoso"])])),
            progress: { _ in }
        )

        guard case .awaitingConfirmation(let id, let summary) = outcome else {
            Issue.record("expected .awaitingConfirmation, got \(outcome)")
            return
        }
        #expect(summary.contains("Kekoso"))
        #expect(summary.contains("Кекосо"))
        #expect(vocabulary.removeCallCount == 0, "правило не должно исчезнуть до нажатия человеком")

        try queue.confirm(id: id)

        #expect(vocabulary.removeCallCount == 1)
        #expect(vocabulary.lastRemovedWord == "Kekoso")
    }

    @Test("Отказ человека убирает vocabulary_remove из очереди, ничего не удаляя")
    func vocabularyRemoveDeniedDoesNotDelete() async throws {
        let vocabulary = FakeVocabularyEditor()
        vocabulary.entriesToReturn = [VocabularyEntry(word: "Kekoso", replacement: "Кекосо")]
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: FakeModelStore())
        let tools = MCPDestructiveTools(queue: queue)

        let outcome = await tools.run(
            makeRequest(tool: "vocabulary_remove", arguments: .object(["words": .array(["Kekoso"])])),
            progress: { _ in }
        )
        guard case .awaitingConfirmation(let id, _) = outcome else {
            Issue.record("expected .awaitingConfirmation")
            return
        }

        queue.deny(id: id)

        #expect(queue.status(of: id) == .denied, "отказ обязан быть явным denied, а не таймаутом")
        #expect(vocabulary.removeCallCount == 0)
    }

    // MARK: - AC8 — model_remove не удаляет модель до подтверждения, показывает освобождаемые ГБ

    @Test("model_remove не удаляет модель немедленно, а заявка называет объём освобождаемого места")
    func modelRemoveWaitsForConfirmationAndShowsFreedSpace() async throws {
        let model = makeModel(identifier: "big-model", sizeBytes: 5_000_000_000)
        let modelStore = FakeModelStore(installed: [model])
        let queue = MCPConfirmationQueue(vocabulary: FakeVocabularyEditor(), modelStore: modelStore)
        let tools = MCPDestructiveTools(queue: queue, knownModels: [model])
        // Ожидание считается на языке интерфейса — тем же путём, что и сама заявка:
        // единицы измерения в ней теперь переводятся вместе с текстом, и системный
        // `ByteCountFormatter` ловил бы язык машины, а не поведение кода.
        let expectedSize = Int64(5_000_000_000).formatted(.byteCount(style: .file).locale(Localized.locale))

        let outcome = await tools.run(
            makeRequest(tool: "model_remove", arguments: .object(["identifier": "big-model"])),
            progress: { _ in }
        )

        guard case .awaitingConfirmation(let id, let summary) = outcome else {
            Issue.record("expected .awaitingConfirmation, got \(outcome)")
            return
        }
        #expect(summary.contains("big-model") || summary.contains(model.displayName))
        #expect(summary.contains(expectedSize), "заявка обязана называть объём освобождаемого места")
        #expect(modelStore.removeCallCount == 0, "модель не должна исчезнуть до нажатия человеком")

        try queue.confirm(id: id)

        #expect(modelStore.removeCallCount == 1)
        #expect(modelStore.lastRemovedIdentifier == "big-model")
    }

    @Test("model_remove с неизвестным идентификатором не создаёт заявку, а честно отказывает")
    func modelRemoveUnknownIdentifierFails() async throws {
        let queue = MCPConfirmationQueue(vocabulary: FakeVocabularyEditor(), modelStore: FakeModelStore())
        let tools = MCPDestructiveTools(queue: queue, knownModels: [])

        let outcome = await tools.run(
            makeRequest(tool: "model_remove", arguments: .object(["identifier": "ghost-model"])),
            progress: { _ in }
        )

        guard case .failed(let error) = outcome else {
            Issue.record("expected .failed, got \(outcome)")
            return
        }
        #expect(error.message.contains("ghost-model"))
    }

    // MARK: - Модель, уже удалённая другим путём, не удаляется повторно

    @Test("Подтверждение заявки на модель, уже удалённую другим путём, не зовёт remove повторно")
    func confirmingModelRemovalAfterExternalRemovalDoesNotCallRemoveAgain() throws {
        let model = makeModel(identifier: "already-gone")
        let modelStore = FakeModelStore(installed: [model])
        let queue = MCPConfirmationQueue(vocabulary: FakeVocabularyEditor(), modelStore: modelStore)

        let (id, _) = queue.submitModelRemoval(model)
        modelStore.simulateExternalRemoval(of: model)

        try queue.confirm(id: id)

        #expect(modelStore.removeCallCount == 0)
    }

    @Test("Двойное подтверждение одной и той же заявки удаляет ровно один раз")
    func doubleConfirmExecutesExactlyOnce() throws {
        let vocabulary = FakeVocabularyEditor()
        vocabulary.entriesToReturn = [VocabularyEntry(word: "Kekoso", replacement: "Кекосо")]
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: FakeModelStore())

        let (id, _) = queue.submitVocabularyRemoval(words: ["Kekoso"])
        try queue.confirm(id: id)
        try queue.confirm(id: id)

        #expect(vocabulary.removeCallCount == 1)
    }

    // MARK: - AC9 — заявка без ответа истекает по TTL, а не висит вечно

    @Test("Неотвеченная заявка отвечает pending до дедлайна и expired после — стабильно на любом опросе")
    func unattendedRequestExpiresAfterTTLAndStaysExpired() {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let queue = MCPConfirmationQueue(
            vocabulary: FakeVocabularyEditor(),
            modelStore: FakeModelStore(),
            ttl: 60,
            now: { clock }
        )

        let (id, _) = queue.submitVocabularyRemoval(words: ["Kekoso"])
        #expect(queue.status(of: id) == .pending, "первый опрос, задолго до дедлайна")

        clock = clock.addingTimeInterval(59)
        #expect(queue.status(of: id) == .pending, "опрос за секунду до дедлайна — всё ещё pending")

        clock = clock.addingTimeInterval(2)
        #expect(queue.status(of: id) == .expired, "первый опрос после дедлайна — уже expired")

        // Сотый опрос намного позже дедлайна не должен отличаться от первого — заявка не
        // оживает и не отвечает так, будто она всё ещё pending.
        for offset in stride(from: 100, through: 10_000, by: 100) {
            clock = Date(timeIntervalSince1970: 1_000_000 + 61 + Double(offset))
            #expect(queue.status(of: id) == .expired)
        }
    }

    @Test("Заявка на неизвестный id отвечает unknown, а не pending")
    func unknownRequestIDRespondsUnknown() {
        let queue = MCPConfirmationQueue(vocabulary: FakeVocabularyEditor(), modelStore: FakeModelStore())

        #expect(queue.status(of: UUID()) == .unknown)
    }

    @Test("Подтверждение и отказ по неизвестному id — тихий no-op, не крэш и не создание заявки")
    func confirmAndDenyOnUnknownIDAreNoOps() throws {
        let queue = MCPConfirmationQueue(vocabulary: FakeVocabularyEditor(), modelStore: FakeModelStore())
        let unknownID = UUID()

        try queue.confirm(id: unknownID)
        queue.deny(id: unknownID)

        #expect(queue.status(of: unknownID) == .unknown)
        #expect(queue.pendingConfirmations.isEmpty)
    }

    // MARK: - Наблюдаемый список заявок для будущего экрана подтверждений

    @Test("pendingConfirmations несёт только заявки, ещё ожидающие решения")
    func pendingConfirmationsExcludesResolvedRequests() throws {
        let vocabulary = FakeVocabularyEditor()
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: FakeModelStore())

        let (pendingID, _) = queue.submitVocabularyRemoval(words: ["one"])
        let (deniedID, _) = queue.submitVocabularyRemoval(words: ["two"])
        queue.deny(id: deniedID)

        #expect(queue.pendingConfirmations.map(\.id) == [pendingID])
    }

    // MARK: - REV-2 — повторный вызов на ту же цель не плодит вторую заявку

    @Test("Повторный submitVocabularyRemoval на то же слово, пока заявка pending, возвращает тот же id и summary")
    func repeatedVocabularyRemovalWhilePendingReturnsSameRequest() {
        let vocabulary = FakeVocabularyEditor()
        vocabulary.entriesToReturn = [VocabularyEntry(word: "Kekoso", replacement: "Кекосо")]
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: FakeModelStore())

        let (firstID, firstSummary) = queue.submitVocabularyRemoval(words: ["Kekoso"])
        let (secondID, secondSummary) = queue.submitVocabularyRemoval(words: ["KEKOSO"])

        #expect(firstID == secondID, "агент, повторивший вызов, не должен получить вторую заявку на то же слово")
        #expect(firstSummary == secondSummary)
        #expect(queue.trackedEntryCount == 1)
    }

    @Test("После confirm повторный submitVocabularyRemoval сообщает confirmed вместо новой заявки, и не удаляет дважды")
    func repeatedVocabularyRemovalAfterConfirmReportsConfirmedStatus() throws {
        let vocabulary = FakeVocabularyEditor()
        vocabulary.entriesToReturn = [VocabularyEntry(word: "Kekoso", replacement: "Кекосо")]
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: FakeModelStore())

        let (id, _) = queue.submitVocabularyRemoval(words: ["Kekoso"])
        try queue.confirm(id: id)

        let (secondID, secondSummary) = queue.submitVocabularyRemoval(words: ["Kekoso"])

        #expect(secondID == id, "агент обязан узнать исход именно этой заявки, а не завести новую")
        #expect(secondSummary == MCPConfirmationLogic.message(for: .confirmed))
        #expect(vocabulary.removeCallCount == 1, "повторный опрос не должен вызвать удаление второй раз")
    }

    @Test("После deny повторный submitModelRemoval сообщает denied вместо новой заявки")
    func repeatedModelRemovalAfterDenyReportsDeniedStatus() throws {
        let model = makeModel(identifier: "big-model")
        let modelStore = FakeModelStore(installed: [model])
        let queue = MCPConfirmationQueue(vocabulary: FakeVocabularyEditor(), modelStore: modelStore)

        let (id, _) = queue.submitModelRemoval(model)
        queue.deny(id: id)

        let (secondID, secondSummary) = queue.submitModelRemoval(model)

        #expect(secondID == id)
        #expect(secondSummary == MCPConfirmationLogic.message(for: .denied))
        #expect(modelStore.removeCallCount == 0)
    }

    @Test("После истечения TTL повторный submitVocabularyRemoval сообщает expired вместо новой заявки")
    func repeatedVocabularyRemovalAfterExpiryReportsExpiredStatus() {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let vocabulary = FakeVocabularyEditor()
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: FakeModelStore(), ttl: 60, now: { clock })

        let (id, _) = queue.submitVocabularyRemoval(words: ["Kekoso"])
        clock = clock.addingTimeInterval(61)

        let (secondID, secondSummary) = queue.submitVocabularyRemoval(words: ["Kekoso"])

        #expect(secondID == id)
        #expect(secondSummary == MCPConfirmationLogic.message(for: .expired))
        #expect(vocabulary.removeCallCount == 0)
    }

    @Test("Повторный vocabulary_remove после confirm — успешный текст, а не второе awaitingConfirmation")
    func destructiveToolsSecondCallAfterConfirmReturnsTextNotAwaiting() async throws {
        let vocabulary = FakeVocabularyEditor()
        vocabulary.entriesToReturn = [VocabularyEntry(word: "Kekoso", replacement: "Кекосо")]
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: FakeModelStore())
        let tools = MCPDestructiveTools(queue: queue)

        let firstOutcome = await tools.run(
            makeRequest(tool: "vocabulary_remove", arguments: .object(["words": .array(["Kekoso"])])),
            progress: { _ in }
        )
        guard case .awaitingConfirmation(let id, _) = firstOutcome else {
            Issue.record("expected .awaitingConfirmation on first call, got \(firstOutcome)")
            return
        }
        try queue.confirm(id: id)

        let secondOutcome = await tools.run(
            makeRequest(tool: "vocabulary_remove", arguments: .object(["words": .array(["Kekoso"])])),
            progress: { _ in }
        )

        guard case .text = secondOutcome else {
            Issue.record("expected .text once confirmed, got \(secondOutcome)")
            return
        }
        #expect(vocabulary.removeCallCount == 1)
    }

    @Test("MCPDestructiveTools: повторный вызов model_remove после deny возвращает .failed с явным denied-текстом")
    func destructiveToolsSecondCallAfterDenyReturnsFailed() async throws {
        let model = makeModel(identifier: "big-model")
        let modelStore = FakeModelStore(installed: [model])
        let queue = MCPConfirmationQueue(vocabulary: FakeVocabularyEditor(), modelStore: modelStore)
        let tools = MCPDestructiveTools(queue: queue, knownModels: [model])

        let firstOutcome = await tools.run(
            makeRequest(tool: "model_remove", arguments: .object(["identifier": "big-model"])),
            progress: { _ in }
        )
        guard case .awaitingConfirmation(let id, _) = firstOutcome else {
            Issue.record("expected .awaitingConfirmation on first call, got \(firstOutcome)")
            return
        }
        queue.deny(id: id)

        let secondOutcome = await tools.run(
            makeRequest(tool: "model_remove", arguments: .object(["identifier": "big-model"])),
            progress: { _ in }
        )

        guard case .failed(let error) = secondOutcome else {
            Issue.record("expected .failed once denied, got \(secondOutcome)")
            return
        }
        #expect(error.message.contains("denied"))
        #expect(modelStore.removeCallCount == 0)
    }

    // REV-4 закрывал утечку в разрешениях на путь: подтверждённый путь привязывался
    // к канонической цели на момент подтверждения, чтобы подмена симлинка после «да» не
    // открыла другой файл. Проверявший это тест снят вместе с самим механизмом — доступ
    // к файлам больше не спрашивается вовсе (решение владельца продукта, 2026-08-28,
    // см. `MCPTranscriptionTools.runTranscribeFile`). Заметка оставлена намеренно: если
    // разрешения на путь вернутся, вернуть придётся и эту проверку, а не только allowlist.

    // MARK: - REV-9 — рост словаря заявок ограничен

    @Test("Заявки, истёкшие достаточно давно (2×ttl от создания), вычищаются и не растят словарь без предела")
    func staleExpiredEntriesAreEventuallyPurged() {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let editor = FakeVocabularyEditor()
        let queue = MCPConfirmationQueue(vocabulary: editor, modelStore: FakeModelStore(), ttl: 60, now: { clock })

        for index in 0..<50 {
            _ = queue.submitVocabularyRemoval(words: ["word-\(index)"])
        }
        #expect(queue.trackedEntryCount == 50)

        // Далеко за пределами TTL и его окна на дочтение статуса (2×ttl) — все 50 заявок уже
        // должны считаться протухшими для целей хранения, а не только "expired".
        clock = clock.addingTimeInterval(1_000)

        let (newID, _) = queue.submitVocabularyRemoval(words: ["fresh-word"])

        #expect(
            queue.trackedEntryCount == 1,
            "старые заявки обязаны быть вычищены при следующей подаче, оставив только свежую"
        )
        #expect(queue.status(of: newID) == .pending)
    }
}
