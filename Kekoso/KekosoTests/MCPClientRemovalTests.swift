//
//  MCPClientRemovalTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// `MCPClientInstaller.remove(_:)` — снятие записи `kekoso` у клиента.
///
/// Все внешние процессы здесь фейковые, а пути `~/.claude.json` и `~/.codex/config.toml`
/// заменены временными файлами теста: у разработчика оба файла живые, и сьют, который их
/// правит, сносит настоящую рабочую настройку.
///
/// Фейки заведены свои, а не переиспользованы из `MCPClientInstallerTests`: там они
/// `private` внутри сьюта, и вытаскивать их наружу ради второго сьюта значило бы связать
/// два независимых набора тестов общим типом, который любой из них вправе поменять.
@Suite("MCPClientInstaller — снятие записи у клиента")
struct MCPClientRemovalTests {
    private let helperPath = "/Applications/Kekoso.app/Contents/MacOS/kekoso-mcp"

    // MARK: - Фейки

    private final class RemovalProcessRunner: MCPProcessRunning, @unchecked Sendable {
        private(set) var invocations: [[String]] = []
        var exitCode: Int32 = 0

        func run(executable: String, arguments: [String]) -> MCPProcessResult {
            invocations.append([executable] + arguments)
            return MCPProcessResult(
                exitCode: exitCode,
                standardOutput: "",
                standardError: exitCode == 0 ? "" : "no such subcommand"
            )
        }
    }

    private struct RemovalLocator: MCPClientLocating {
        var locations: [MCPClientKind: MCPClientLocation]

        func locate(_ kind: MCPClientKind) -> MCPClientLocation {
            locations[kind] ?? .notFound
        }
    }

    private struct RemovalBundleOpener: MCPDesktopBundleOpening {
        func open(bundleURL: URL) {}
    }

    // MARK: - Обвязка

    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MCPClientRemovalTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeInstaller(
        locations: [MCPClientKind: MCPClientLocation],
        processRunner: MCPProcessRunning,
        directory: URL
    ) -> MCPClientInstaller {
        MCPClientInstaller(dependencies: MCPClientInstaller.Dependencies(
            locator: RemovalLocator(locations: locations),
            processRunner: processRunner,
            desktopBundleOpener: RemovalBundleOpener(),
            bundleDestinationDirectory: directory,
            claudeCodeConfigPath: directory.appendingPathComponent(".claude.json").path,
            codexConfigPath: directory.appendingPathComponent("config.toml").path,
            helperPath: helperPath
        ))
    }

    /// Конфиг Claude Code с нашей записью и с чужой рядом — чужая обязана пережить снятие.
    private func writeClaudeCodeConfig(at path: String) throws {
        let json = """
        {"numStartups":41,"mcpServers":{"kekoso":{"type":"stdio","command":"\(helperPath)","args":[]},\
        "other":{"type":"stdio","command":"/usr/local/bin/other","args":[]}}}
        """
        try json.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func servers(inClaudeCodeConfigAt path: String) throws -> [String: MCPValue] {
        let data = try #require(FileManager.default.contents(atPath: path))
        let root = try MCPValue.decoder.decode(MCPValue.self, from: data)
        return try #require(root["mcpServers"]?.object)
    }

    // MARK: - Claude Code

    @Test("Claude Code: снятие идёт через claude mcp remove --scope user — тем же scope, что и установка")
    func claudeCodeRemovesViaCLI() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent(".claude.json").path
        try writeClaudeCodeConfig(at: configPath)
        let runner = RemovalProcessRunner()

        let outcome = makeInstaller(
            locations: [.claudeCode: .found(path: "/usr/local/bin/claude")],
            processRunner: runner,
            directory: directory
        ).remove(.claudeCode)

        #expect(outcome == .removedViaCLI)
        #expect(runner.invocations == [["/usr/local/bin/claude", "mcp", "remove", "kekoso", "--scope", "user"]])
        // Файл мы не трогали — за нас это делает сам CLI, которого здесь нет по-настоящему.
        #expect(try servers(inClaudeCodeConfigAt: configPath).keys.contains("kekoso"))
    }

    @Test("Claude Code: без CLI запись убирается запасной правкой, чужие записи целы")
    func claudeCodeRemovesViaFallback() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent(".claude.json").path
        try writeClaudeCodeConfig(at: configPath)

        let outcome = makeInstaller(
            locations: [:],
            processRunner: RemovalProcessRunner(),
            directory: directory
        ).remove(.claudeCode)

        #expect(outcome == .removedViaFallbackEdit)
        let remaining = try servers(inClaudeCodeConfigAt: configPath)
        #expect(remaining["kekoso"] == nil)
        #expect(remaining["other"] != nil)

        // Соседние поля файла — не наши и не должны пострадать: `~/.claude.json` это живое
        // состояние CLI целиком, а не только список серверов.
        let data = try #require(FileManager.default.contents(atPath: configPath))
        let root = try MCPValue.decoder.decode(MCPValue.self, from: data)
        #expect(root["numStartups"]?.int == 41)
    }

    @Test("Claude Code: отказ CLI не оставляет запись — снятие переходит на прямую правку")
    func claudeCodeFallsBackWhenCLIFails() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent(".claude.json").path
        try writeClaudeCodeConfig(at: configPath)
        let runner = RemovalProcessRunner()
        runner.exitCode = 1

        let outcome = makeInstaller(
            locations: [.claudeCode: .found(path: "/usr/local/bin/claude")],
            processRunner: runner,
            directory: directory
        ).remove(.claudeCode)

        #expect(outcome == .removedViaFallbackEdit)
        #expect(try servers(inClaudeCodeConfigAt: configPath)["kekoso"] == nil)
    }

    @Test("Снимать нечего — это не ошибка и не повод запускать процесс")
    func nothingToRemove() throws {
        let directory = try makeTempDirectory()
        let runner = RemovalProcessRunner()

        let outcome = makeInstaller(
            locations: [.claudeCode: .found(path: "/usr/local/bin/claude")],
            processRunner: runner,
            directory: directory
        ).remove(.claudeCode)

        #expect(outcome == .notInstalled)
        #expect(runner.invocations.isEmpty)
    }

    // MARK: - Codex

    @Test("Codex: снятие идёт через codex mcp remove — симметрично codex mcp add")
    func codexRemovesViaCLI() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent("config.toml").path
        try "[mcp_servers.kekoso]\ncommand = \"\(helperPath)\"\n".write(
            toFile: configPath, atomically: true, encoding: .utf8
        )
        let runner = RemovalProcessRunner()

        let outcome = makeInstaller(
            locations: [.codex: .found(path: "/usr/local/bin/codex")],
            processRunner: runner,
            directory: directory
        ).remove(.codex)

        #expect(outcome == .removedViaCLI)
        #expect(runner.invocations == [["/usr/local/bin/codex", "mcp", "remove", "kekoso"]])
    }

    @Test("Codex: без CLI секция убирается из config.toml, чужие таблицы целы")
    func codexRemovesViaFallback() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent("config.toml").path
        try """
        [model]
        name = "gpt-5"

        [mcp_servers.kekoso]
        command = "\(helperPath)"

        [mcp_servers.other]
        command = "/usr/local/bin/other"
        """.write(toFile: configPath, atomically: true, encoding: .utf8)

        let outcome = makeInstaller(
            locations: [:],
            processRunner: RemovalProcessRunner(),
            directory: directory
        ).remove(.codex)

        #expect(outcome == .removedViaFallbackEdit)
        let toml = try String(contentsOfFile: configPath, encoding: .utf8)
        #expect(!toml.contains("[mcp_servers.kekoso]"))
        #expect(toml.contains("[mcp_servers.other]"))
        #expect(toml.contains("[model]"))
    }

    // MARK: - Claude Desktop

    @Test("Claude Desktop: снятия у нас нет — честный отказ с адресом, а не молчаливая неудача")
    func claudeDesktopIsManualOnly() throws {
        let directory = try makeTempDirectory()
        let runner = RemovalProcessRunner()

        let outcome = makeInstaller(
            locations: [.claudeDesktop: .found(path: "/Applications/Claude.app")],
            processRunner: runner,
            directory: directory
        ).remove(.claudeDesktop)

        guard case .manualOnly(let reason) = outcome else {
            Issue.record("для Claude Desktop снятие обязано быть ручным")
            return
        }
        #expect(reason == MCPClientKind.claudeDesktop.manualRemovalNote)
        #expect(reason.isEmpty == false)
        #expect(runner.invocations.isEmpty)
    }

    @Test("Подсказка про ручное снятие есть только у Claude Desktop")
    func manualRemovalNoteOnlyForDesktop() {
        #expect(MCPClientKind.claudeCode.manualRemovalNote == nil)
        #expect(MCPClientKind.codex.manualRemovalNote == nil)
        #expect(MCPClientKind.claudeDesktop.manualRemovalNote != nil)
    }

    // MARK: - Кнопка в карточке

    @Test("Кнопка снятия появляется только там, где запись наша")
    func removalButtonVisibility() {
        #expect(MCPClientCardLogic.removalActionTitle(for: .upToDate) == "Remove")
        #expect(MCPClientCardLogic.removalActionTitle(for: .stalePath(previousCommand: "/old")) == "Remove")
        #expect(MCPClientCardLogic.removalActionTitle(for: .notInstalled) == nil)
        #expect(MCPClientCardLogic.removalActionTitle(for: .notFound) == nil)
        #expect(MCPClientCardLogic.removalActionTitle(for: .checking) == nil)
        // Чужой сервер под именем `kekoso` снимать нельзя ровно так же, как нельзя
        // перезаписывать (AC20).
        #expect(MCPClientCardLogic.removalActionTitle(for: .foreignEntry(existingCommand: "/other")) == nil)
    }
}
