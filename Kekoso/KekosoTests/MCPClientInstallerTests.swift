//
//  MCPClientInstallerTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// `MCPClientInstaller` — установка `kekoso-mcp` штатным средством самого клиента: `claude
/// mcp add-json` для Claude Code, `codex mcp add` для Codex/ChatGPT desktop, установка
/// расширения `.mcpb` через `NSWorkspace` для Claude Desktop. Прямая правка файла — только
/// запасной путь, когда штатного средства на машине нет, и только атомарно.
///
/// Все внешние процессы здесь — фейки: реальный `claude`/`codex` в сьюте никогда не
/// запускается, а пути `~/.claude.json` и `~/.codex/config.toml` заменены на временные
/// файлы теста. Это жёсткое требование — у разработчика оба файла живые и рабочие.
@Suite("MCPClientInstaller — установка в клиентов штатными средствами")
struct MCPClientInstallerTests {
    private let helperPath = "/Applications/Kekoso.app/Contents/MacOS/kekoso-mcp"

    // MARK: - Фейки

    /// Записывает каждый вызов внешнего процесса вместо того, чтобы его правда запускать —
    /// иначе сьют либо зависел бы от того, стоит ли `claude`/`codex` на машине CI, либо
    /// молча трогал бы настоящие конфиги разработчика.
    private final class FakeProcessRunner: MCPProcessRunning, @unchecked Sendable {
        private(set) var invocations: [FakeProcessInvocation] = []
        var resultToReturn = MCPProcessResult(exitCode: 0, standardOutput: "", standardError: "")

        func run(executable: String, arguments: [String]) -> MCPProcessResult {
            invocations.append(FakeProcessInvocation(executable: executable, arguments: arguments))
            return resultToReturn
        }
    }

    /// Один зафиксированный вызов внешнего процесса — вынесен из `FakeProcessRunner`,
    /// а не вложен в него, чтобы не превышать допустимую глубину вложенности типов.
    private struct FakeProcessInvocation: Equatable {
        let executable: String
        let arguments: [String]
    }

    /// Подменяет поиск клиента на машине — независимо от того, что реально установлено
    /// на машине, где выполняется сьют.
    private struct FakeLocator: MCPClientLocating {
        var locations: [MCPClientKind: MCPClientLocation]

        func locate(_ kind: MCPClientKind) -> MCPClientLocation {
            locations[kind] ?? .notFound
        }
    }

    /// Подменяет `NSWorkspace.open` — тест не должен реально открывать Finder/диалог
    /// установки расширения.
    private final class FakeDesktopBundleOpener: MCPDesktopBundleOpening, @unchecked Sendable {
        private(set) var openedURLs: [URL] = []

        func open(bundleURL: URL) {
            openedURLs.append(bundleURL)
        }
    }

    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MCPClientInstallerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// `claudeCodeConfigPath`/`codexConfigPath` строятся по имени файла внутри `directory` —
    /// во всех тестах ниже это ровно тот путь, куда тест сам пишет "уже существующий" конфиг,
    /// так что отдельные параметры под них были бы избыточным дублированием вызова.
    private func makeInstaller(
        locations: [MCPClientKind: MCPClientLocation],
        processRunner: MCPProcessRunning,
        desktopBundleOpener: MCPDesktopBundleOpening,
        directory: URL
    ) -> MCPClientInstaller {
        MCPClientInstaller(dependencies: MCPClientInstaller.Dependencies(
            locator: FakeLocator(locations: locations),
            processRunner: processRunner,
            desktopBundleOpener: desktopBundleOpener,
            bundleDestinationDirectory: directory,
            claudeCodeConfigPath: directory.appendingPathComponent(".claude.json").path,
            codexConfigPath: directory.appendingPathComponent("config.toml").path,
            helperPath: helperPath
        ))
    }

    // MARK: - Claude Code — установка штатным `claude mcp add-json`

    // AC1: запись kekoso с абсолютным путём, остальные записи файла не изменены.
    @Test("Claude Code: установка идёт через claude mcp add-json --scope user")
    func claudeCodeInstallsViaCLI() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent(".claude.json").path
        let foreignContent = """
        {"projects":{"/some/project":{}},"mcpServers":{"other-tool":{"command":"/usr/local/bin/other"}}}
        """
        try foreignContent.write(toFile: configPath, atomically: true, encoding: .utf8)

        let runner = FakeProcessRunner()
        let claudePath = "/fake/.local/bin/claude"
        let installer = makeInstaller(
            locations: [.claudeCode: .found(path: claudePath)],
            processRunner: runner,
            desktopBundleOpener: FakeDesktopBundleOpener(),
            directory: directory
        )

        let outcome = installer.install(.claudeCode)

        #expect(outcome == .installedViaCLI)
        #expect(runner.invocations.count == 1)
        let invocation = try #require(runner.invocations.first)
        #expect(invocation.executable == claudePath)
        #expect(invocation.arguments.first == "mcp")
        #expect(invocation.arguments[1] == "add-json")
        #expect(invocation.arguments[2] == MCPClientConfigLogic.entryName)
        #expect(invocation.arguments[3].contains(helperPath))
        #expect(invocation.arguments.contains("--scope"))
        #expect(invocation.arguments.contains("user"))
    }

    // Пока claude найден, ~/.claude.json не правится нами напрямую — это 74 КБ живого
    // состояния CLI с известным кустом багов о порче при неатомарной read-modify-write.
    @Test("Claude Code: пока claude найден, файл конфига не правится нами напрямую")
    func claudeCodeConfigUntouchedWhenCLIFound() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent(".claude.json").path
        let originalContent = """
        {"projects":{"/some/project":{}},"mcpServers":{"other-tool":{"command":"/usr/local/bin/other"}}}
        """
        try originalContent.write(toFile: configPath, atomically: true, encoding: .utf8)

        let installer = makeInstaller(
            locations: [.claudeCode: .found(path: "/fake/.local/bin/claude")],
            processRunner: FakeProcessRunner(),
            desktopBundleOpener: FakeDesktopBundleOpener(),
            directory: directory
        )

        _ = installer.install(.claudeCode)

        let contentAfter = try String(contentsOfFile: configPath, encoding: .utf8)
        #expect(contentAfter == originalContent)
    }

    // MARK: - Claude Desktop — нативный диалог, конфиг не правится

    // AC17: Claude Desktop получает нативный диалог установки расширения, config.json
    // приложением не правится.
    @Test("Claude Desktop: установка открывает .mcpb, config.json не создаётся и не правится")
    func claudeDesktopOpensNativeInstaller() throws {
        let directory = try makeTempDirectory()
        let untouchedConfigPath = directory.appendingPathComponent("claude_desktop_config.json").path
        let opener = FakeDesktopBundleOpener()

        let installer = makeInstaller(
            locations: [.claudeDesktop: .found(path: "/Applications/Claude.app")],
            processRunner: FakeProcessRunner(),
            desktopBundleOpener: opener,
            directory: directory
        )

        let outcome = installer.install(.claudeDesktop)

        #expect(outcome == .openedDesktopInstaller)
        #expect(opener.openedURLs.count == 1)
        let bundleURL = try #require(opener.openedURLs.first)
        #expect(FileManager.default.fileExists(atPath: bundleURL.path))
        #expect(bundleURL.pathExtension == "mcpb")
        #expect(FileManager.default.fileExists(atPath: untouchedConfigPath) == false)
    }

    // В записи Claude Desktop нет url и нет type: "http" — встретив такую, Claude Desktop
    // вырезает всю секцию mcpServers.
    @Test("Claude Desktop: манифест внутри .mcpb не содержит url и http-транспорт")
    func claudeDesktopManifestInsideBundleHasNoHTTP() throws {
        let directory = try makeTempDirectory()
        let opener = FakeDesktopBundleOpener()

        let installer = makeInstaller(
            locations: [.claudeDesktop: .found(path: "/Applications/Claude.app")],
            processRunner: FakeProcessRunner(),
            desktopBundleOpener: opener,
            directory: directory
        )

        _ = installer.install(.claudeDesktop)
        let bundleURL = try #require(opener.openedURLs.first)

        let manifestText = try readManifest(fromBundleAt: bundleURL)
        #expect(manifestText.contains("\"url\"") == false)
        #expect(manifestText.contains("\"http\"") == false)
        #expect(manifestText.contains("\"stdio\""))
        #expect(manifestText.contains(helperPath))
    }

    /// Разворачивает `.mcpb` через `/usr/bin/unzip`, реальный инструмент системы, а не
    /// собственный код чтения zip — так тест проверяет то, что реально откроет Claude
    /// Desktop, а не то, что предполагает написавший `MCPBundleBuilder`.
    private func readManifest(fromBundleAt bundleURL: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", bundleURL.path, "manifest.json"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    // MARK: - Codex / ChatGPT desktop — одна кнопка, один файл

    // AC18: одна кнопка «Codex / ChatGPT desktop» пишет в ~/.codex/config.toml один раз
    // и обслуживает обе поверхности.
    @Test("Codex: установка идёт через codex mcp add, ровно один вызов на обе поверхности")
    func codexInstallsViaCLIOnce() throws {
        let directory = try makeTempDirectory()
        let runner = FakeProcessRunner()
        let codexCLIPath = "/Applications/ChatGPT.app/Contents/Resources/codex"

        let installer = makeInstaller(
            locations: [.codex: .found(path: codexCLIPath)],
            processRunner: runner,
            desktopBundleOpener: FakeDesktopBundleOpener(),
            directory: directory
        )

        let outcome = installer.install(.codex)

        #expect(outcome == .installedViaCLI)
        #expect(runner.invocations.count == 1)
        let invocation = try #require(runner.invocations.first)
        #expect(invocation.executable == codexCLIPath)
        #expect(invocation.arguments.first == "mcp")
        #expect(invocation.arguments[1] == "add")
        #expect(invocation.arguments.contains(MCPClientConfigLogic.entryName))
        #expect(invocation.arguments.contains(helperPath))
    }

    // MARK: - Запасная правка файла — только когда штатного средства нет

    @Test("Codex: без CLI на машине запись уходит в config.toml запасной правкой")
    func codexFallsBackToDirectEditWhenCLIMissing() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent("config.toml").path
        let originalTOML = """
        [mcp_servers.other-tool]
        command = "/usr/local/bin/other-tool"
        """
        try originalTOML.write(toFile: configPath, atomically: true, encoding: .utf8)

        let installer = makeInstaller(
            locations: [.codex: .notFound],
            processRunner: FakeProcessRunner(),
            desktopBundleOpener: FakeDesktopBundleOpener(),
            directory: directory
        )

        let outcome = installer.install(.codex)
        #expect(outcome == .installedViaFallbackEdit)

        let resultTOML = try String(contentsOfFile: configPath, encoding: .utf8)
        #expect(MCPClientConfigLogic.codexCommand(named: "other-tool", in: resultTOML) == "/usr/local/bin/other-tool")
        #expect(MCPClientConfigLogic.codexCommand(in: resultTOML) == helperPath)

        let attributes = try FileManager.default.attributesOfItem(atPath: configPath)
        let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
        #expect(permissions.uint16Value & 0o777 == 0o600)
    }

    // Запасная правка файла переживает прерывание на середине без потери чужих записей:
    // артефакт незавершённой предыдущей попытки в том же каталоге не должен повлиять
    // на результат следующей — temp пишется под собственным уникальным именем и
    // переименовывается атомарно поверх цели, старое содержимое остаётся бэкапом.
    @Test("Fallback-правка Claude Code переживает артефакт прерванной прошлой попытки")
    func fallbackEditSurvivesStaleInterruptionArtifact() throws {
        let directory = try makeTempDirectory()
        let configPath = directory.appendingPathComponent(".claude.json").path
        let originalContent = """
        {"projects":{"/some/project":{}},"mcpServers":{"other-tool":{"command":"/usr/local/bin/other"}}}
        """
        try originalContent.write(toFile: configPath, atomically: true, encoding: .utf8)

        // Артефакт «прерванной прошлой попытки» — temp-файл, оставшийся в том же каталоге
        // после гипотетического обрыва процесса до rename.
        let staleTempPath = directory.appendingPathComponent(".claude.json.stale-crash.tmp").path
        try "garbage-from-interrupted-run".write(toFile: staleTempPath, atomically: true, encoding: .utf8)

        let entry = try #require(MCPClientConfigLogic.makeEntry(helperPath: helperPath))
        let merged = try MCPConfigFileEditor.mergeClaudeCodeEntry(entry: entry, configPath: configPath)

        #expect(merged["projects"]?["/some/project"] != nil)
        #expect(merged["mcpServers"]?["other-tool"]?["command"]?.string == "/usr/local/bin/other")
        let kekosoEntry = try #require(merged["mcpServers"]?["kekoso"])
        #expect(MCPClientConfigLogic.claudeCodeCommand(from: kekosoEntry) == helperPath)

        let resultContent = try String(contentsOfFile: configPath, encoding: .utf8)
        #expect(resultContent.contains("other-tool"))
        #expect(resultContent.contains(helperPath))

        // Артефакт прошлой попытки остаётся на месте, не будучи ни прочитанным, ни
        // случайно принятым за целевой файл.
        let staleContent = try String(contentsOfFile: staleTempPath, encoding: .utf8)
        #expect(staleContent == "garbage-from-interrupted-run")

        // Бэкап оригинала снят до перезаписи.
        let backupContent = try String(contentsOfFile: configPath + ".bak", encoding: .utf8)
        #expect(backupContent == originalContent)
    }

    // MARK: - Тест не трогает реальные файлы разработчика

    @Test("Пути к конфигам инжектируются — реальные ~/.claude.json и ~/.codex/config.toml не участвуют")
    func testNeverTouchesRealHomeConfigFiles() throws {
        let directory = try makeTempDirectory()
        let realClaudeConfig = ("~/.claude.json" as NSString).expandingTildeInPath
        let realCodexConfig = ("~/.codex/config.toml" as NSString).expandingTildeInPath

        let installer = makeInstaller(
            locations: [.claudeCode: .notFound, .codex: .notFound],
            processRunner: FakeProcessRunner(),
            desktopBundleOpener: FakeDesktopBundleOpener(),
            directory: directory
        )

        let attributesBeforeClaude = try? FileManager.default.attributesOfItem(atPath: realClaudeConfig)
        let attributesBeforeCodex = try? FileManager.default.attributesOfItem(atPath: realCodexConfig)

        _ = installer.install(.claudeCode)
        _ = installer.install(.codex)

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
