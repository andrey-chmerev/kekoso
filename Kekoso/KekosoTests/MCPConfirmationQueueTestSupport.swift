//
//  MCPConfirmationQueueTestSupport.swift
//  KekosoTests
//

import Foundation
import KekosoMCPKit
@testable import Kekoso

/// Фейки для `MCPConfirmationQueueTests` — вынесены в отдельный файл тем же приёмом, что и
/// `MCPLibraryToolsTestSupport.swift`: тесты растут (REV-2, REV-4, REV-9, REV-21), а фейки —
/// общая инфраструктура для всех них, а не часть какого-то одного сценария.

/// Фейк `VocabularyEditing`, считающий вызовы `remove(word:)` — тест обязан отличить «правило
/// ещё не удалено» от «удалено», а не полагаться на побочный эффект на диске. `remove(word:)`
/// реально убирает запись из `entriesToReturn` (а не только считает вызовы) — это нужно REV-21:
/// `MCPConfirmationQueue.isStillValid(_:)` сверяет подтверждённое удаление с текущим
/// `vocabulary.list()`, и фейк, не отражающий удаление в своём состоянии, скрыл бы дефект вместо
/// того, чтобы его ловить.
@MainActor
final class FakeVocabularyEditor: VocabularyEditing {
    var entriesToReturn: [VocabularyEntry] = []
    private(set) var removeCallCount = 0
    private(set) var lastRemovedWord: String?

    func add(word: String, replacement: String) throws -> VocabularyMergeOutcome {
        VocabularyLogic.MergeOutcome(
            entries: entriesToReturn + [VocabularyEntry(word: word, replacement: replacement)],
            added: 1, updated: 0, unchanged: 0, skipped: []
        )
    }

    func remove(word: String) throws {
        removeCallCount += 1
        lastRemovedWord = word
        let key = VocabularyEntry.matchKey(for: word)
        entriesToReturn.removeAll { $0.matchKey == key }
    }

    func list() throws -> [VocabularyEntry] { entriesToReturn }

    /// Симулирует правило, добавленное заново после удаления (REV-21) — `vocabulary_add` не
    /// требует подтверждения человека по решению владельца продукта, так что агент вполне может
    /// воссоздать слово в пределах окна памяти уже исполненной заявки на удаление.
    func simulateReAdd(word: String, replacement: String) {
        entriesToReturn.append(VocabularyEntry(word: word, replacement: replacement))
    }
}

/// Фейк `ModelStore`, считающий вызовы `remove(_:)` и умеющий симулировать удаление модели
/// другим путём (`simulateExternalRemoval`) — то, что доказывает, что подтверждение заявки на
/// уже отсутствующую модель не пытается удалить её второй раз. `simulateReinstall(of:)` —
/// симметричный случай для REV-21, тот же принцип, что и `simulateReAdd` у `FakeVocabularyEditor`.
nonisolated final class FakeModelStore: ModelStore, @unchecked Sendable {
    private let lock = NSLock()
    private var installedSnapshot: [ModelDescriptor]
    private(set) var removeCallCount = 0
    private(set) var lastRemovedIdentifier: String?

    init(installed: [ModelDescriptor] = []) {
        installedSnapshot = installed
    }

    func installedModels() -> [ModelDescriptor] {
        lock.lock()
        defer { lock.unlock() }
        return installedSnapshot
    }

    func download(_ model: ModelDescriptor, progress: @escaping (DownloadProgress) -> Void) async throws {}

    func verify(_ model: ModelDescriptor) throws {}

    func remove(_ model: ModelDescriptor) throws {
        lock.lock()
        removeCallCount += 1
        lastRemovedIdentifier = model.identifier
        installedSnapshot.removeAll { $0.identifier == model.identifier }
        lock.unlock()
    }

    func simulateExternalRemoval(of model: ModelDescriptor) {
        lock.lock()
        installedSnapshot.removeAll { $0.identifier == model.identifier }
        lock.unlock()
    }

    /// Симулирует модель, установленную заново после удаления (REV-21) — та же ситуация, что
    /// `simulateReAdd` у `FakeVocabularyEditor`, только для `model_remove`.
    func simulateReinstall(of model: ModelDescriptor) {
        lock.lock()
        if !installedSnapshot.contains(where: { $0.identifier == model.identifier }) {
            installedSnapshot.append(model)
        }
        lock.unlock()
    }
}
