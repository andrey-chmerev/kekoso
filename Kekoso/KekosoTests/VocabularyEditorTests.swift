//
//  VocabularyEditorTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты общей склейки словаря (`VocabularyEditor`, Task 21, R10, AC10): один тип вместо
/// повторной сборки «прочитать → слить одну запись → записать → сообщить» в каждом
/// потребителе (сегодня — `VocabularyView`, завтра — MCP-инструмент `vocabulary_add`).
@MainActor
@Suite("Общий сервис словаря (VocabularyEditor)")
struct VocabularyEditorTests {
    /// Подставное хранилище — тот же приём, что `AppEnvironmentVocabularyTests`:
    /// `VocabularyStoring`, живущий в памяти, без диска.
    private final class StubStore: VocabularyStoring, @unchecked Sendable {
        var storage: [VocabularyEntry]
        var loadError: Error?

        init(entries: [VocabularyEntry] = []) {
            storage = entries
        }

        func load() throws -> VocabularyLoad {
            if let loadError { throw loadError }
            return VocabularyLoad(entries: storage)
        }

        func replaceAll(_ entries: [VocabularyEntry]) throws {
            storage = entries
        }
    }

    // MARK: - add

    @Test("add в пустой словарь создаёт запись, сохраняет её на диске и зовёт сигнал")
    func addToEmptyDictionaryCreatesEntryAndPersists() throws {
        let store = StubStore()
        var changedCount = 0
        let editor = VocabularyEditor(store: store) { changedCount += 1 }

        let outcome = try editor.add(word: "OpenAI", replacement: "")

        #expect(outcome.added == 1)
        #expect(outcome.entries.count == 1)
        #expect(store.storage.map(\.word) == ["OpenAI"])
        #expect(changedCount == 1, "без сигнала правило доедет до диктовки только после перезапуска (AC10)")
    }

    @Test("add поверх записи с тем же искомым в другом регистре обновляет её, а не дублирует (R2, AC13)")
    func addWithDifferentCaseUpdatesExistingEntry() throws {
        let store = StubStore(entries: [VocabularyEntry(word: "OpenAI", replacement: "ОпенЭйАй", source: .manual)])
        let editor = VocabularyEditor(store: store) {}

        let outcome = try editor.add(word: "openai", replacement: "ОупенЭйАй")

        #expect(outcome.added == 0)
        #expect(outcome.updated == 1)
        #expect(outcome.entries.count == 1)
        #expect(store.storage.count == 1)
        #expect(store.storage.first?.replacement == "ОупенЭйАй")
    }

    @Test("add пустого по существу искомого не пишет на диск и не зовёт сигнал")
    func addBlankWordDoesNotPersist() throws {
        let store = StubStore(entries: [VocabularyEntry(word: "Kekoso", source: .manual)])
        var changedCount = 0
        let editor = VocabularyEditor(store: store) { changedCount += 1 }

        let outcome = try editor.add(word: " \u{00A0} ", replacement: "")

        #expect(!outcome.skipped.isEmpty)
        #expect(store.storage.map(\.word) == ["Kekoso"], "неизменившийся словарь не должен переписываться на диске")
        #expect(changedCount == 0)
    }

    @Test("без хранилища add бросает baseDirectoryUnavailable и не зовёт сигнал")
    func addWithoutStoreThrows() {
        var changedCount = 0
        let editor = VocabularyEditor(store: nil) { changedCount += 1 }

        #expect(throws: VocabularyStoreError.baseDirectoryUnavailable) {
            try editor.add(word: "OpenAI", replacement: "")
        }
        #expect(changedCount == 0)
    }

    // MARK: - remove

    @Test("remove удаляет существующую запись и зовёт сигнал")
    func removeExistingEntryPersistsAndSignals() throws {
        let store = StubStore(entries: [
            VocabularyEntry(word: "OpenAI", source: .manual),
            VocabularyEntry(word: "Kekoso", source: .manual)
        ])
        var changedCount = 0
        let editor = VocabularyEditor(store: store) { changedCount += 1 }

        try editor.remove(word: "openai")

        #expect(store.storage.map(\.word) == ["Kekoso"])
        #expect(changedCount == 1)
    }

    @Test("remove несуществующего искомого не трогает диск и не зовёт сигнал")
    func removeMissingEntryDoesNothing() throws {
        let store = StubStore(entries: [VocabularyEntry(word: "Kekoso", source: .manual)])
        var changedCount = 0
        let editor = VocabularyEditor(store: store) { changedCount += 1 }

        try editor.remove(word: "OpenAI")

        #expect(store.storage.map(\.word) == ["Kekoso"])
        #expect(changedCount == 0, "лишняя запись без изменений не должна давать диктовке повод перечитать словарь")
    }

    // MARK: - list

    @Test("list схлопывает повторы по matchKey (REV-5) — то же правило, что применяет compile")
    func listCollapsesDuplicatesByMatchKey() throws {
        let store = StubStore(entries: [
            VocabularyEntry(word: "OpenAI", replacement: "старое", source: .manual),
            VocabularyEntry(word: "openai", replacement: "новое", source: .manual)
        ])
        let editor = VocabularyEditor(store: store) {}

        let entries = try editor.list()

        #expect(entries.count == 1)
        #expect(entries.first?.replacement == "новое")
    }

    @Test("без хранилища list бросает baseDirectoryUnavailable")
    func listWithoutStoreThrows() {
        let editor = VocabularyEditor(store: nil) {}

        #expect(throws: VocabularyStoreError.baseDirectoryUnavailable) {
            try editor.list()
        }
    }
}
