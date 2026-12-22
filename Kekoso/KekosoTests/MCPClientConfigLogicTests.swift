//
//  MCPClientConfigLogicTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// `MCPClientConfigLogic` — генерация точных сниппетов для трёх ИИ-клиентов и сравнение
/// уже существующей записи с нашей. Сравнение здесь важнее генерации: `~/.claude.json` —
/// живое состояние CLI, и молча переписать в нём чужую запись значит сломать человеку рабочий
/// инструмент (AC20), а «наша запись, ничего не трогаем» обязана оставаться именно ничего
/// не трогающей (AC19).
@Suite("MCPClientConfigLogic — конфиги ИИ-клиентов")
struct MCPClientConfigLogicTests {
    private let helperPath = "/Applications/Kekoso.app/Contents/Helpers/kekoso-mcp"

    // MARK: - Абсолютность пути

    @Test("Относительный путь к хелперу отвергается — в конфиге клиента он не резолвится")
    func relativePathIsRejected() {
        #expect(MCPClientConfigLogic.makeEntry(helperPath: "kekoso-mcp") == nil)
        #expect(MCPClientConfigLogic.makeEntry(helperPath: "./Helpers/kekoso-mcp") == nil)
    }

    @Test("Абсолютный путь к хелперу принимается")
    func absolutePathIsAccepted() {
        let entry = MCPClientConfigLogic.makeEntry(helperPath: helperPath)
        #expect(entry?.command == helperPath)
    }

    // MARK: - Claude Code (JSON)

    @Test("Запись Claude Code разбирается обратно без потерь")
    func claudeCodeEntryRoundTrips() throws {
        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath, args: ["--stdio"]))
        let snippet = MCPClientConfigLogic.claudeCodeEntry(for: entry)

        let data = try MCPValue.encoder.encode(snippet)
        let decoded = try MCPValue.decoder.decode(MCPValue.self, from: data)

        #expect(decoded == snippet)
        #expect(decoded["type"]?.string == "stdio")
        #expect(decoded["command"]?.string == helperPath)
        #expect(MCPClientConfigLogic.claudeCodeCommand(from: decoded) == helperPath)
    }

    @Test("Текстовый сниппет Claude Code содержит абсолютный путь")
    func claudeCodeSnippetTextContainsAbsolutePath() throws {
        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath))
        let text = MCPClientConfigLogic.claudeCodeSnippetText(for: entry)
        #expect(text.contains(helperPath))
        #expect(text.isEmpty == false)
    }

    // MARK: - Codex / ChatGPT desktop (TOML)

    @Test("TOML-секция Codex разбирается обратно без потерь")
    func codexSnippetRoundTrips() throws {
        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath, args: ["--stdio", "--quiet"]))
        let toml = MCPClientConfigLogic.codexSnippet(for: entry)

        let parsed = try #require(MCPClientConfigLogic.parseCodexTable(named: MCPClientConfigLogic.entryName, in: toml))
        #expect(parsed.command == helperPath)
        #expect(parsed.args == ["--stdio", "--quiet"])
    }

    @Test("Секция Codex без аргументов разбирается без потерь")
    func codexSnippetWithoutArgsRoundTrips() throws {
        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath))
        let toml = MCPClientConfigLogic.codexSnippet(for: entry)

        let parsed = try #require(MCPClientConfigLogic.parseCodexTable(named: MCPClientConfigLogic.entryName, in: toml))
        #expect(parsed.command == helperPath)
        #expect(parsed.args.isEmpty)
    }

    @Test("Наша секция Codex находится среди чужих таблиц конфига")
    func codexTableIsFoundAmongOtherTables() throws {
        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath))
        let ourSection = MCPClientConfigLogic.codexSnippet(for: entry)
        let fullConfig = """
        [mcp_servers.other-tool]
        command = "/usr/local/bin/other-tool"

        \(ourSection)
        [some_other_table]
        key = "value"
        """

        #expect(MCPClientConfigLogic.codexCommand(in: fullConfig) == helperPath)
    }

    // MARK: - Claude Desktop (manifest .mcpb)

    @Test("Манифест Claude Desktop разбирается обратно без потерь")
    func claudeDesktopManifestRoundTrips() throws {
        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath, args: ["--stdio"]))
        let manifest = MCPClientConfigLogic.claudeDesktopManifest(for: entry)

        let data = try MCPValue.encoder.encode(manifest)
        let decoded = try MCPValue.decoder.decode(MCPValue.self, from: data)

        #expect(decoded == manifest)
        #expect(decoded["manifest_version"]?.string == "0.3")
        #expect(MCPClientConfigLogic.claudeDesktopCommand(from: decoded) == helperPath)
    }

    // Claude Desktop вырезает всю секцию mcpServers целиком, если встречает в записи url
    // или "type": "http" — манифест обязан использовать только stdio через command/args.
    @Test("Манифест Claude Desktop никогда не содержит url или транспорт http")
    func claudeDesktopManifestNeverUsesHTTP() throws {
        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath))
        let text = MCPClientConfigLogic.claudeDesktopManifestText(for: entry)

        #expect(text.contains("\"url\"") == false)
        #expect(text.contains("\"http\"") == false)
        #expect(text.contains("\"stdio\""))
    }

    // MARK: - Сравнение с уже существующей записью — три исхода плюс переезд приложения

    @Test("Записи kekoso нет вовсе — статус «не установлено»")
    func comparisonWhenNotInstalled() throws {
        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath))
        let status = MCPClientConfigLogic.compareInstallation(existingCommand: nil, ourEntry: entry)
        #expect(status == .notInstalled)
    }

    // AC19: наша запись, путь совпадает — ничего не переписываем.
    @Test("Наша запись с совпадающим путём — уже установлено (AC19)")
    func comparisonWhenUpToDate() throws {
        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath))
        let status = MCPClientConfigLogic.compareInstallation(existingCommand: helperPath, ourEntry: entry)
        #expect(status == .upToDate)
    }

    // AC20: имя kekoso занято другим инструментом — не перезаписывать молча.
    @Test("Запись с именем kekoso, указывающая на другую программу, — чужая (AC20)")
    func comparisonWhenForeign() throws {
        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath))
        let foreignCommand = "/usr/local/bin/some-other-mcp-server"
        let status = MCPClientConfigLogic.compareInstallation(existingCommand: foreignCommand, ourEntry: entry)
        #expect(status == .foreignEntry(existingCommand: foreignCommand))
    }

    // Приложение переехало (обновилось на новый том, переустановилось): та же программа,
    // другой абсолютный путь. Это наша запись с устаревшим путём, а не чужая запись.
    @Test("Тот же хелпер по другому пути опознаётся как наша запись, а не чужая")
    func comparisonWhenPathIsStale() throws {
        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath))
        let previousPath = "/Applications/Old Location/Kekoso.app/Contents/Helpers/kekoso-mcp"
        let status = MCPClientConfigLogic.compareInstallation(existingCommand: previousPath, ourEntry: entry)
        #expect(status == .stalePath(previousCommand: previousPath))
    }

    // MARK: - Сниппет генерируется и без установленного клиента (R26)

    @Test("Сниппет генерируется для всех трёх клиентов независимо от того, найден ли клиент")
    func snippetGeneratedRegardlessOfClientDiscovery() throws {
        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath))

        for kind in MCPClientKind.allCases {
            let text = MCPClientConfigLogic.snippetText(for: kind, entry: entry)
            #expect(text.isEmpty == false)
            #expect(text.contains(helperPath))
        }
    }
}
