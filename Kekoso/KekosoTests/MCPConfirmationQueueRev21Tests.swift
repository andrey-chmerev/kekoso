//
//  MCPConfirmationQueueRev21Tests.swift
//  KekosoTests
//

import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

/// REV-21: цель, пересозданная после того, как её удаление уже было подтверждено (правило
/// словаря добавлено заново через `vocabulary_add`, который подтверждения не требует; модель
/// установлена заново), — новое намерение агента, а не судьба старой заявки. Вынесено в
/// `extension MCPConfirmationQueueTests` в отдельном файле, а не дописано в основной suite:
/// `MCPConfirmationQueueTests.swift` уже вплотную подошёл к порогу `type_body_length` (300 строк
/// тела типа), и дальнейший рост тела одного `struct` — не повод раздувать этот порог, когда
/// у Swift Testing suite и так собирается из всех `extension` одного типа независимо от файла.
@MainActor
extension MCPConfirmationQueueTests {
    @Test("После confirm и повторного добавления того же слова submitVocabularyRemoval заводит новую заявку")
    func repeatedVocabularyRemovalAfterRecreationStartsNewRequest() throws {
        let vocabulary = FakeVocabularyEditor()
        vocabulary.entriesToReturn = [VocabularyEntry(word: "foo", replacement: "bar")]
        let queue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: FakeModelStore())

        let (firstID, _) = queue.submitVocabularyRemoval(words: ["foo"])
        try queue.confirm(id: firstID)
        #expect(vocabulary.removeCallCount == 1)

        // Правило добавлено заново — vocabulary_add подтверждения не требует по решению
        // владельца продукта. (REV-2, что до пересоздания повторный опрос узнаёт судьбу старой
        // заявки, уже проверен `repeatedVocabularyRemovalAfterConfirmReportsConfirmedStatus`.)
        vocabulary.simulateReAdd(word: "foo", replacement: "baz")

        let (secondID, secondSummary) = queue.submitVocabularyRemoval(words: ["foo"])

        #expect(secondID != firstID, "пересозданное правило — новое намерение, а не судьба старой заявки")
        #expect(queue.status(of: secondID) == .pending)
        #expect(secondSummary.contains("baz"), "заявка обязана называть текущую (новую) замену, а не старую")

        try queue.confirm(id: secondID)
        #expect(vocabulary.removeCallCount == 2, "второе, реально новое удаление обязано произойти")
    }

    @Test("После confirm и переустановки той же модели submitModelRemoval заводит новую заявку")
    func repeatedModelRemovalAfterReinstallStartsNewRequest() throws {
        let model = makeModel(identifier: "big-model")
        let modelStore = FakeModelStore(installed: [model])
        let queue = MCPConfirmationQueue(vocabulary: FakeVocabularyEditor(), modelStore: modelStore)

        let (firstID, _) = queue.submitModelRemoval(model)
        try queue.confirm(id: firstID)
        #expect(modelStore.removeCallCount == 1)

        // REV-2 (эхо confirmed до переустановки) для той же ветки `isStillValid` уже проверен
        // словарным тестом выше — сама ветка общая для словаря и модели.
        modelStore.simulateReinstall(of: model)

        let (secondID, _) = queue.submitModelRemoval(model)

        #expect(secondID != firstID, "переустановленная модель — новое намерение, а не судьба старой заявки")
        #expect(queue.status(of: secondID) == .pending)

        try queue.confirm(id: secondID)
        #expect(modelStore.removeCallCount == 2, "второе, реально новое удаление обязано произойти")
    }
}
