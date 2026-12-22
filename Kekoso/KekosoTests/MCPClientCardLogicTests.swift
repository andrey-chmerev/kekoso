//
//  MCPClientCardLogicTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// `MCPClientCardLogic` — как найденность клиента на машине и сравнение уже существующей
/// записи складываются в одно состояние карточки, и что каждое состояние показывает и
/// разрешает. Найденность важнее сравнения: если клиента физически нет на машине, карточка
/// обязана честно сказать «не найден» (AC16), а не подставлять результат сравнения записи,
/// которую некому было создать.
@Suite("MCPClientCardLogic — карточка ИИ-клиента")
struct MCPClientCardLogicTests {
    private let helperPath = "/Applications/Kekoso.app/Contents/Helpers/kekoso-mcp"

    private func makeEntry() throws -> MCPClientConfigLogic.MCPClientEntry {
        try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath))
    }

    // MARK: - Ненайденный клиент (AC16)

    @Test("Ненайденный клиент показывает «не найден», кнопка установки недоступна, копирование работает (AC16)")
    func notFoundClientDisablesInstallButKeepsCopy() {
        // Найденность гейтит сравнение записи первой — даже если бы запись оказалась
        // «уже установлено», ненайденный клиент всё равно обязан остаться «не найден».
        let state = MCPClientCardLogic.state(location: .notFound, installationStatus: .upToDate)

        #expect(state == .notFound)
        #expect(MCPClientCardLogic.statusText(for: state) == "Not found")
        #expect(MCPClientCardLogic.isPrimaryActionEnabled(for: state) == false)
        #expect(MCPClientCardLogic.isCopyConfigEnabled(for: state) == true)
    }

    // MARK: - Совпадающая запись (AC19)

    @Test("Уже установленная и совпадающая запись меняет статус на «уже установлено» и ничего не переписывает (AC19)")
    func matchingEntryBecomesAlreadyInstalled() throws {
        let entry = try makeEntry()
        let installationStatus = MCPClientConfigLogic.compareInstallation(
            existingCommand: entry.command,
            ourEntry: entry
        )

        let state = MCPClientCardLogic.state(
            location: .found(path: "/opt/homebrew/bin/claude"),
            installationStatus: installationStatus
        )

        #expect(state == .upToDate)
        #expect(MCPClientCardLogic.statusText(for: state) == "Already installed")
        #expect(MCPClientCardLogic.primaryActionTitle(for: state) == nil)
        #expect(MCPClientCardLogic.isPrimaryActionEnabled(for: state) == false)
    }

    // MARK: - Чужая запись (AC20)

    @Test("Запись с нашим именем, но чужая, предлагает другое имя или отмену — не молчаливую перезапись (AC20)")
    func foreignEntryOffersChoiceInsteadOfSilentOverwrite() throws {
        let entry = try makeEntry()
        let existingCommand = "/usr/local/bin/some-other-mcp-server"
        let installationStatus = MCPClientConfigLogic.compareInstallation(
            existingCommand: existingCommand,
            ourEntry: entry
        )

        let state = MCPClientCardLogic.state(
            location: .found(path: "/opt/homebrew/bin/claude"),
            installationStatus: installationStatus
        )

        guard case .foreignEntry(let reportedCommand) = state else {
            Issue.record("Ожидался .foreignEntry, получено \(state)")
            return
        }
        #expect(reportedCommand == existingCommand)
        // Нет кнопки, которая тихо перезапишет чужую запись, — только пояснение и выбор.
        #expect(MCPClientCardLogic.primaryActionTitle(for: state) == nil)
        #expect(MCPClientCardLogic.isPrimaryActionEnabled(for: state) == false)
        #expect(MCPClientCardLogic.foreignEntryExplanation(existingCommand: existingCommand).contains(existingCommand))
    }

    // MARK: - Устаревший путь

    @Test("Устаревший путь показывается как «путь устарел», а не как «не установлено»")
    func stalePathIsDistinctFromNotInstalled() throws {
        let entry = try makeEntry()
        let previousCommand = "/Applications/Setapp/Kekoso.app/Contents/Helpers/kekoso-mcp"
        let installationStatus = MCPClientConfigLogic.compareInstallation(
            existingCommand: previousCommand,
            ourEntry: entry
        )

        let state = MCPClientCardLogic.state(
            location: .found(path: "/Applications/Claude.app"),
            installationStatus: installationStatus
        )

        #expect(state == .stalePath(previousCommand: previousCommand))
        #expect(MCPClientCardLogic.statusText(for: state) == "Path is outdated")
        #expect(MCPClientCardLogic.statusText(for: state) != MCPClientCardLogic.statusText(for: .notInstalled))
        #expect(MCPClientCardLogic.primaryActionTitle(for: state) == "Update path")
        #expect(MCPClientCardLogic.isPrimaryActionEnabled(for: state) == true)
    }

    // MARK: - Codex / ChatGPT desktop

    @Test("Строка Codex честно называет обе поверхности")
    func codexRowNamesBothSurfaces() {
        let title = MCPClientKind.codex.displayName
        #expect(title.contains("Codex"))
        #expect(title.contains("ChatGPT"))
    }

    // MARK: - Начальное состояние — `.checking`, не пустой экран (REV-10)

    @Test("Состояние «проверяется» показывает осмысленный статус и не даёт нажать действие (REV-10)")
    func checkingStateIsNotBlank() {
        let state = MCPClientCardLogic.State.checking

        #expect(MCPClientCardLogic.statusText(for: state) == "Checking…")
        #expect(MCPClientCardLogic.statusText(for: state).isEmpty == false)
        #expect(MCPClientCardLogic.primaryActionTitle(for: state) == nil)
        #expect(MCPClientCardLogic.isPrimaryActionEnabled(for: state) == false)
        // Копирование сниппета не зависит от того, дочитано ли состояние клиента (R26/AC16).
        #expect(MCPClientCardLogic.isCopyConfigEnabled(for: state) == true)
    }

    // MARK: - Построение карточки не читает диск (REV-10)

    @Test("Повторное построение значения карточки не обращается к поставщикам найденности и записи (REV-10)")
    func rebuildingCardValueDoesNotReReadClientConfig() throws {
        let entry = try makeEntry()
        var locationCallCount = 0
        var existingCommandCallCount = 0

        // Симулирует то, что `MCPView.body` делает при каждом переключении тумблера: заново
        // строит значение `MCPClientCardView` (SwiftUI вызывает `init` на каждую перестройку
        // родителя). Раньше это означало разбор `~/.claude.json`/`~/.codex/config.toml` на
        // каждый такой вызов; сейчас `init` этих закрытий не трогает вовсе — их читает только
        // `.task`, который запускается один раз за идентичность карточки, а не на каждую
        // перестройку значения.
        for _ in 0..<5 {
            _ = MCPClientCardView(
                kind: .claudeCode,
                entry: entry,
                location: {
                    locationCallCount += 1
                    return .found(path: "/opt/homebrew/bin/claude")
                },
                existingCommand: {
                    existingCommandCallCount += 1
                    return entry.command
                }
            )
        }

        #expect(locationCallCount == 0)
        #expect(existingCommandCallCount == 0)
    }

    // MARK: - Конфликт имени без нерабочей кнопки (AC20)

    @Test("Пояснение конфликта не предлагает переименование, только честно называет причину (AC20)")
    func foreignEntryExplanationDoesNotOfferRenaming() {
        let existingCommand = "/usr/local/bin/some-other-mcp-server"

        let explanation = MCPClientCardLogic.foreignEntryExplanation(existingCommand: existingCommand)

        #expect(explanation.contains(existingCommand))
        #expect(explanation.contains("won't overwrite"))
        // Раньше текст предлагал «Use a different name» — механизма переименования нет
        // (имя `kekoso` зашито константой в `MCPClientConfigLogic.entryName`), поэтому
        // объяснение больше не должно ссылаться на выбор другого имени.
        #expect(explanation.contains("different name") == false)
    }

    // MARK: - Состояние читается синхронно (не в `.task`)

    @Test("Начальное состояние карточки — одна синхронная функция, ровно то, что вызывает `init`")
    func initialStateIsComputedSynchronously() throws {
        let entry = try makeEntry()

        // Не помечено `async`: как и `MCPClientCardView.init`, вычисление не ждёт цикла
        // отрисовки и не уходит в `.task` — значит, карточка не может дожить до первого
        // кадра с пустым состоянием и мигнуть «не установлено» человеку, у которого клиент
        // уже настроен.
        let combined = MCPClientCardLogic.initialState(
            location: .found(path: "/opt/homebrew/bin/claude"),
            existingCommand: entry.command,
            ourEntry: entry
        )
        let stepByStep = MCPClientCardLogic.state(
            location: .found(path: "/opt/homebrew/bin/claude"),
            installationStatus: MCPClientConfigLogic.compareInstallation(
                existingCommand: entry.command,
                ourEntry: entry
            )
        )

        #expect(combined == stepByStep)
        #expect(combined == .upToDate)
    }
}
