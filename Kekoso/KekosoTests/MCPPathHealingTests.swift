//
//  MCPPathHealingTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// `MCPPathHealing` — самолечение пути к хелперу в уже существующей записи `kekoso`
/// (R28, AC15). Правит только устаревший путь нашей же записи; ничего не создаёт и не
/// трогает чужое.
///
/// Пути `~/.claude.json` и `~/.codex/config.toml` здесь всегда инжектированы через
/// `Dependencies` во временный каталог — тест не должен трогать реальные файлы
/// разработчика, оба живые и рабочие.
@Suite("MCPPathHealing — самолечение пути к хелперу")
struct MCPPathHealingTests {
    private let helperPath = "/Applications/Kekoso.app/Contents/MacOS/kekoso-mcp"

    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MCPPathHealingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeHealing(directory: URL) -> MCPPathHealing {
        MCPPathHealing(dependencies: MCPPathHealing.Dependencies(
            claudeCodeConfigPath: directory.appendingPathComponent(".claude.json").path,
            codexConfigPath: directory.appendingPathComponent("config.toml").path,
            helperPath: helperPath
        ))
    }

    // MARK: - AC15: путь чинится сам, чужие записи не трогаются

    @Test("Claude Code: путь после переезда приложения чинится сам, чужая запись не тронута")
    func claudeCodeHealsStalePathAndKeepsForeignEntry() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent(".claude.json").path
        let staleCommand = "/Users/sample/Downloads/Kekoso.app/Contents/MacOS/kekoso-mcp"
        let original = """
        {"projects":{"/some/project":{}},"mcpServers":{\
        "other-tool":{"command":"/usr/local/bin/other"},\
        "kekoso":{"command":"\(staleCommand)","type":"stdio"}}}
        """
        try original.write(toFile: configPath, atomically: true, encoding: .utf8)

        let healing = makeHealing(directory: directory)
        let outcome = healing.healAll()[.claudeCode]

        #expect(outcome == .healed(previousCommand: staleCommand))

        let data = try #require(FileManager.default.contents(atPath: configPath))
        let root = try MCPValue.decoder.decode(MCPValue.self, from: data)
        let kekosoEntry = try #require(root["mcpServers"]?["kekoso"])
        #expect(MCPClientConfigLogic.claudeCodeCommand(from: kekosoEntry) == helperPath)
        #expect(root["mcpServers"]?["other-tool"]?["command"]?.string == "/usr/local/bin/other")
        #expect(root["projects"]?["/some/project"] != nil)
    }

    // MARK: - Новых записей без действия человека не создаётся

    @Test("Codex: записи kekoso нет — новая запись не создаётся")
    func codexDoesNotCreateNewEntry() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent("config.toml").path
        let original = """
        [mcp_servers.other-tool]
        command = "/usr/local/bin/other-tool"
        """
        try original.write(toFile: configPath, atomically: true, encoding: .utf8)

        let healing = makeHealing(directory: directory)
        let outcome = healing.healAll()[.codex]

        #expect(outcome == .notInstalled)

        let resultTOML = try String(contentsOfFile: configPath, encoding: .utf8)
        #expect(resultTOML == original)
        #expect(MCPClientConfigLogic.codexCommand(in: resultTOML) == nil)
    }

    // MARK: - Чужая запись с именем kekoso не трогается вовсе

    @Test("Codex: запись kekoso принадлежит другому инструменту — не трогаем")
    func codexLeavesForeignKekosoEntryUntouched() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent("config.toml").path
        let original = """
        [mcp_servers.kekoso]
        command = "/usr/local/bin/someone-elses-tool"
        """
        try original.write(toFile: configPath, atomically: true, encoding: .utf8)

        let healing = makeHealing(directory: directory)
        let outcome = healing.healAll()[.codex]

        #expect(outcome == .foreignEntry)

        let resultTOML = try String(contentsOfFile: configPath, encoding: .utf8)
        #expect(resultTOML == original)
    }

    // MARK: - Отсутствие конфига клиента не ошибка

    @Test("Claude Code: конфига на диске нет вовсе — не ошибка, просто нечего чинить")
    func claudeCodeMissingConfigIsNotAnError() throws {
        let directory = try makeTempDirectory()

        let healing = makeHealing(directory: directory)
        let outcome = healing.healAll()[.claudeCode]

        #expect(outcome == .notInstalled)
        let configPath = directory.appendingPathComponent(".claude.json").path
        #expect(FileManager.default.fileExists(atPath: configPath) == false)
    }

    // MARK: - Совпадающий путь не переписывается

    @Test("Codex: путь уже совпадает с фактическим — файл не переписывается")
    func codexUpToDatePathIsNotRewritten() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent("config.toml").path
        let original = """
        [mcp_servers.kekoso]
        command = "\(helperPath)"
        """
        try original.write(toFile: configPath, atomically: true, encoding: .utf8)
        let modificationDateBefore = try FileManager.default.attributesOfItem(
            atPath: configPath
        )[.modificationDate] as? Date

        let healing = makeHealing(directory: directory)
        let outcome = healing.healAll()[.codex]

        #expect(outcome == .alreadyUpToDate)

        let resultTOML = try String(contentsOfFile: configPath, encoding: .utf8)
        #expect(resultTOML == original)
        let modificationDateAfter = try FileManager.default.attributesOfItem(
            atPath: configPath
        )[.modificationDate] as? Date
        #expect(modificationDateBefore == modificationDateAfter)
    }

    // MARK: - Тест не трогает реальные файлы разработчика

    @Test("Пути к конфигам инжектируются — реальные ~/.claude.json и ~/.codex/config.toml не участвуют")
    func testNeverTouchesRealHomeConfigFiles() throws {
        let directory = try makeTempDirectory()
        let realClaudeConfig = ("~/.claude.json" as NSString).expandingTildeInPath
        let realCodexConfig = ("~/.codex/config.toml" as NSString).expandingTildeInPath

        let attributesBeforeClaude = try? FileManager.default.attributesOfItem(atPath: realClaudeConfig)
        let attributesBeforeCodex = try? FileManager.default.attributesOfItem(atPath: realCodexConfig)

        let healing = makeHealing(directory: directory)
        _ = healing.healAll()

        let attributesAfterClaude = try? FileManager.default.attributesOfItem(atPath: realClaudeConfig)
        let attributesAfterCodex = try? FileManager.default.attributesOfItem(atPath: realCodexConfig)

        let modificationDateBeforeClaude = attributesBeforeClaude?[.modificationDate] as? Date
        let modificationDateAfterClaude = attributesAfterClaude?[.modificationDate] as? Date
        let modificationDateBeforeCodex = attributesBeforeCodex?[.modificationDate] as? Date
        let modificationDateAfterCodex = attributesAfterCodex?[.modificationDate] as? Date

        #expect(modificationDateBeforeClaude == modificationDateAfterClaude)
        #expect(modificationDateBeforeCodex == modificationDateAfterCodex)
    }
}
