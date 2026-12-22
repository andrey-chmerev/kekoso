//
//  ActiveModelLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing

@testable import Kekoso

/// Разрешение активной модели (R9, R12): сохранённый идентификатор мягко деградирует в
/// первую установленную модель, если сам не найден среди установленных; после удаления
/// активной приложению нужно решить, какую модель предложить взамен.
@Suite("Разрешение активной модели (ActiveModelLogic)")
struct ActiveModelLogicTests {
    // MARK: - Фикстуры

    private func makeModel(_ identifier: String) -> ModelDescriptor {
        ModelDescriptor(
            identifier: identifier,
            displayName: identifier,
            directoryName: identifier,
            repoRemotePath: "TestOwner/\(identifier)",
            componentPaths: ["file.bin"],
            approximateTotalSizeBytes: 1
        )
    }

    // MARK: - resolve

    @Test("resolve: сохранённый идентификатор совпадает с установленной моделью → она и возвращается")
    func resolveReturnsStoredWhenInstalled() {
        let first = makeModel("first")
        let second = makeModel("second")

        let resolved = ActiveModelLogic.resolve(stored: "second", installed: [first, second])

        #expect(resolved == second)
    }

    @Test("resolve: сохранённое значение имеет приоритет над порядком списка")
    func resolveStoredWinsOverListOrder() {
        let first = makeModel("first")
        let second = makeModel("second")
        let third = makeModel("third")

        // "second" не первый в списке — но должен вернуться именно он, а не first.
        let resolved = ActiveModelLogic.resolve(stored: "second", installed: [first, second, third])

        #expect(resolved == second)
    }

    @Test("resolve: неизвестный идентификатор деградирует в первую установленную модель")
    func resolveFallsBackToFirstWhenStoredUnknown() {
        let first = makeModel("first")
        let second = makeModel("second")

        // "removed-long-ago" — модель, каталог которой удалён между запусками (Edge Case).
        let resolved = ActiveModelLogic.resolve(stored: "removed-long-ago", installed: [first, second])

        #expect(resolved == first)
    }

    @Test("resolve: отсутствующее сохранённое значение деградирует в первую установленную модель")
    func resolveFallsBackToFirstWhenStoredIsNil() {
        let first = makeModel("first")
        let second = makeModel("second")

        let resolved = ActiveModelLogic.resolve(stored: nil, installed: [first, second])

        #expect(resolved == first)
    }

    @Test("resolve: пустой список установленных моделей → nil, даже если сохранённое значение есть")
    func resolveReturnsNilWhenNoneInstalled() {
        let resolved = ActiveModelLogic.resolve(stored: "first", installed: [])

        #expect(resolved == nil)
    }

    // MARK: - replacement(afterRemoving:installed:)

    @Test("replacement: при наличии второй установленной модели предлагается именно она")
    func replacementSuggestsRemainingModel() {
        let removed = makeModel("removed")
        let remaining = makeModel("remaining")

        let suggestion = ActiveModelLogic.replacement(afterRemoving: removed, installed: [removed, remaining])

        #expect(suggestion == remaining)
    }

    @Test("replacement: после удаления единственной установленной модели предложить нечего → nil")
    func replacementReturnsNilWhenNoModelsRemain() {
        let removed = makeModel("removed")

        let suggestion = ActiveModelLogic.replacement(afterRemoving: removed, installed: [removed])

        #expect(suggestion == nil)
    }

    @Test("replacement: удаляемая модель уже исключена из installed → тот же результат")
    func replacementWorksWhenInstalledAlreadyExcludesRemoved() {
        let removed = makeModel("removed")
        let remaining = makeModel("remaining")

        // Контракт функции не требует, чтобы removed присутствовала в installed — она
        // исключается по identifier в любом случае (см. doc-комментарий типа).
        let suggestion = ActiveModelLogic.replacement(afterRemoving: removed, installed: [remaining])

        #expect(suggestion == remaining)
    }
}
