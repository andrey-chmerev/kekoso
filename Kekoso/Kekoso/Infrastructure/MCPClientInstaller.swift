//
//  MCPClientInstaller.swift
//  Kekoso
//

import AppKit
import Foundation
import KekosoMCPKit

/// Запуск внешнего процесса за протоколом — единственное место в проекте, где Kekoso
/// порождает чужой процесс (`claude`, `codex`). Без этого шва тест `MCPClientInstaller`
/// либо зависел бы от того, что реально установлено на машине CI, либо молча запускал бы
/// настоящий `claude mcp add-json` против живого `~/.claude.json` разработчика.
protocol MCPProcessRunning: Sendable {
    func run(executable: String, arguments: [String]) -> MCPProcessResult
}

/// Итог запуска внешнего процесса. `exitCode` — единственный сигнал успеха: оба CLI,
/// `claude` и `codex`, отчитываются о неудаче именно кодом возврата и текстом в stderr,
/// а не структурированным ответом.
struct MCPProcessResult: Sendable, Equatable {
    let exitCode: Int32
    let standardOutput: String
    let standardError: String
}

/// Реальный запуск через `Process` — используется только в продакшене.
struct SystemMCPProcessRunner: MCPProcessRunning {
    func run(executable: String, arguments: [String]) -> MCPProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return MCPProcessResult(exitCode: -1, standardOutput: "", standardError: "\(error)")
        }

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return MCPProcessResult(
            exitCode: process.terminationStatus,
            standardOutput: String(data: stdoutData, encoding: .utf8) ?? "",
            standardError: String(data: stderrData, encoding: .utf8) ?? ""
        )
    }
}

/// Открытие собранного `.mcpb` — за протоколом по той же причине, что и `MCPProcessRunning`:
/// тест не должен реально дёргать `NSWorkspace` и показывать человеку диалог установки.
protocol MCPDesktopBundleOpening: Sendable {
    func open(bundleURL: URL)
}

/// Реальное открытие через `NSWorkspace.open` — macOS сам решает, чем открыть `.mcpb`
/// (нативный установщик расширения Claude Desktop), Kekoso об этом не знает и не обязан.
struct WorkspaceMCPDesktopBundleOpener: MCPDesktopBundleOpening {
    func open(bundleURL: URL) {
        NSWorkspace.shared.open(bundleURL)
    }
}

/// Итог попытки установить запись `kekoso` в конкретного клиента.
enum MCPInstallOutcome: Sendable, Equatable {
    /// Установлено штатным средством самого клиента (`claude mcp add-json` / `codex mcp add`).
    case installedViaCLI
    /// Штатного средства на машине не нашлось — запись ушла атомарной правкой файла
    /// напрямую (единственный случай, когда Kekoso пишет в чужой файл состояния сам).
    case installedViaFallbackEdit
    /// Claude Desktop: собранный `.mcpb` открыт через `NSWorkspace` — дальше ведёт
    /// нативный диалог самого клиента, `claude_desktop_config.json` не тронут.
    case openedDesktopInstaller
    /// Установка не удалась — текст причины для показа человеку/лога.
    case failed(reason: String)
}

/// Итог попытки снять запись `kekoso` у конкретного клиента.
///
/// Отдельный тип, а не `MCPInstallOutcome` с новыми случаями: у снятия другой набор исходов
/// (снимать может быть нечего, а Claude Desktop не снимается программно вовсе), и общий тип
/// заставил бы обе стороны обрабатывать случаи, которых у них не бывает.
enum MCPRemovalOutcome: Sendable, Equatable {
    /// Снято штатным средством клиента (`claude mcp remove` / `codex mcp remove`).
    case removedViaCLI
    /// Штатного средства нет или оно отказало — запись убрана атомарной правкой файла.
    case removedViaFallbackEdit
    /// Записи и не было — не ошибка: снятие идемпотентно, и повторный вызов обязан
    /// сообщать «уже нет», а не «не смог».
    case notInstalled
    /// Claude Desktop: расширение ставится его собственным диалогом из `.mcpb` и снимается
    /// только там же. У нас нет ни файла, который можно править, ни команды, которую можно
    /// позвать, — честнее сказать это, чем сделать вид, что кнопка сработала.
    case manualOnly(reason: String)
    /// Снять не удалось — текст причины для показа человеку.
    case failed(reason: String)
}

/// Устанавливает `kekoso-mcp` в ИИ-клиента **штатным средством самого клиента**, а не
/// прямой правкой его конфига.
///
/// Порядок предпочтений один и тот же для всех трёх клиентов: сначала штатный CLI/диалог,
/// и только если его на машине нет — атомарная правка файла как запасной путь. Разница
/// в цене ошибки объясняет, почему это не «удобство», а требование: `~/.claude.json` — это
/// 74 КБ живого состояния CLI (проекты, история, кэши) с известным кустом багов о порче
/// от неатомарной read-modify-write, и штатная команда `claude` избегает этого риска целиком,
/// потому что пишет файл сама и знает его формат лучше нас.
///
/// Claude Desktop — особый случай: у него нет CLI для установки MCP-сервера вовсе, только
/// собственный диалог, который клиент показывает при открытии `.mcpb`. Оттого фолбэка
/// с прямой правкой `claude_desktop_config.json` для него **не существует в принципе** —
/// если человек откажется от диалога, установка просто не происходит.
struct MCPClientInstaller {
    /// Все зависимости явно перечислены, а не собраны через глобальные значения по
    /// умолчанию внутри инициализатора — это и есть структурная гарантия того, что тест
    /// не может случайно задеть реальный `~/.claude.json`, реальный `~/.codex/config.toml`
    /// или реально запустить `claude`/`codex`.
    struct Dependencies {
        let locator: MCPClientLocating
        let processRunner: MCPProcessRunning
        let desktopBundleOpener: MCPDesktopBundleOpening
        let bundleDestinationDirectory: URL
        let claudeCodeConfigPath: String
        let codexConfigPath: String
        let helperPath: String
    }

    private let dependencies: Dependencies

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    /// Продакшен-конструктор: реальный поиск клиентов, реальный запуск процессов,
    /// реальные пути `~/.claude.json` и `~/.codex/config.toml`.
    init(helperPath: String) {
        self.init(dependencies: Dependencies(
            locator: MCPClientLocator(),
            processRunner: SystemMCPProcessRunner(),
            desktopBundleOpener: WorkspaceMCPDesktopBundleOpener(),
            bundleDestinationDirectory: FileManager.default.temporaryDirectory,
            claudeCodeConfigPath: MCPClientKind.claudeCode.configPath,
            codexConfigPath: MCPClientKind.codex.configPath,
            helperPath: helperPath
        ))
    }

    /// Устанавливает `kekoso` в переданного клиента. Путь к хелперу проверяется на
    /// абсолютность здесь же (см. `MCPClientConfigLogic.makeEntry`) — относительный путь
    /// в конфиге клиента не резолвится в принципе, потому не должен уйти дальше этой точки.
    func install(_ kind: MCPClientKind) -> MCPInstallOutcome {
        guard let entry = MCPClientConfigLogic.makeEntry(helperPath: dependencies.helperPath) else {
            return .failed(reason: "Путь к хелперу не абсолютный: \(dependencies.helperPath)")
        }

        switch kind {
        case .claudeCode:
            return installClaudeCode(entry: entry)
        case .codex:
            return installCodex(entry: entry)
        case .claudeDesktop:
            return installClaudeDesktop(entry: entry)
        }
    }

    /// Снимает запись `kekoso` у переданного клиента.
    ///
    /// Снятие устроено чуть иначе, чем установка, и разница намеренная. Установка при отказе
    /// штатного CLI **сообщает об отказе**: записать не то — хуже, чем не записать ничего.
    /// У снятия цена ошибки зеркальная — остаться установленным хуже, чем сняться дважды
    /// (операция идемпотентна), — поэтому отказ CLI переводит нас на прямую правку файла,
    /// а не в ошибку. Это же покрывает случай, когда у установленного на машине CLI попросту
    /// нет подкоманды `mcp remove`: результат для человека остаётся тем, за чем он пришёл.
    func remove(_ kind: MCPClientKind) -> MCPRemovalOutcome {
        switch kind {
        case .claudeCode:
            return removeClaudeCode()
        case .codex:
            return removeCodex()
        case .claudeDesktop:
            return .manualOnly(reason: kind.manualRemovalNote ?? "")
        }
    }
}

// MARK: - Claude Code

private extension MCPClientInstaller {
    /// `claude mcp add-json <name> <json> --scope user` — JSON передаётся тем же текстом,
    /// что видел бы человек, вставляющий сниппет руками (`claudeCodeSnippetText`), чтобы
    /// не заводить второй путь генерации той же записи.
    func installClaudeCode(entry: MCPClientConfigLogic.MCPClientEntry) -> MCPInstallOutcome {
        switch dependencies.locator.locate(.claudeCode) {
        case .found(let cliPath):
            let json = MCPClientConfigLogic.claudeCodeSnippetText(for: entry)
            let result = dependencies.processRunner.run(
                executable: cliPath,
                arguments: ["mcp", "add-json", MCPClientConfigLogic.entryName, json, "--scope", "user"]
            )
            guard result.exitCode == 0 else {
                return .failed(reason: result.standardError)
            }
            return .installedViaCLI
        case .notFound:
            return runFallback {
                _ = try MCPConfigFileEditor.mergeClaudeCodeEntry(
                    entry: entry,
                    configPath: dependencies.claudeCodeConfigPath
                )
            }
        }
    }
}

// MARK: - Codex / ChatGPT desktop

private extension MCPClientInstaller {
    /// `codex mcp add <name> -- <command> [args...]` — одна команда на обе поверхности:
    /// Codex CLI и ChatGPT desktop читают один и тот же `~/.codex/config.toml`, отдельного
    /// пути для ChatGPT desktop нет и не нужно (см. `MCPClientKind`).
    func installCodex(entry: MCPClientConfigLogic.MCPClientEntry) -> MCPInstallOutcome {
        switch dependencies.locator.locate(.codex) {
        case .found(let cliPath):
            let result = dependencies.processRunner.run(
                executable: cliPath,
                arguments: ["mcp", "add", MCPClientConfigLogic.entryName, "--", entry.command] + entry.args
            )
            guard result.exitCode == 0 else {
                return .failed(reason: result.standardError)
            }
            return .installedViaCLI
        case .notFound:
            return runFallback {
                _ = try MCPConfigFileEditor.mergeCodexEntry(entry: entry, configPath: dependencies.codexConfigPath)
            }
        }
    }
}

// MARK: - Снятие записи

private extension MCPClientInstaller {
    /// `claude mcp remove <name> --scope user` — тот же scope, в который писала установка,
    /// иначе команда сняла бы запись из другого места (без `--scope` CLI сам решает, откуда).
    func removeClaudeCode() -> MCPRemovalOutcome {
        let configPath = dependencies.claudeCodeConfigPath
        guard MCPClientCommandReader.claudeCodeCommand(atPath: configPath) != nil else {
            return .notInstalled
        }

        if case .found(let cliPath) = dependencies.locator.locate(.claudeCode) {
            let result = dependencies.processRunner.run(
                executable: cliPath,
                arguments: ["mcp", "remove", MCPClientConfigLogic.entryName, "--scope", "user"]
            )
            if result.exitCode == 0 { return .removedViaCLI }
        }

        return runRemovalFallback {
            try MCPConfigFileEditor.removeClaudeCodeEntry(configPath: configPath)
        }
    }

    /// `codex mcp remove <name>` — симметрично `codex mcp add`, которым ставила установка.
    func removeCodex() -> MCPRemovalOutcome {
        let configPath = dependencies.codexConfigPath
        guard MCPClientCommandReader.codexCommand(atPath: configPath) != nil else {
            return .notInstalled
        }

        if case .found(let cliPath) = dependencies.locator.locate(.codex) {
            let result = dependencies.processRunner.run(
                executable: cliPath,
                arguments: ["mcp", "remove", MCPClientConfigLogic.entryName]
            )
            if result.exitCode == 0 { return .removedViaCLI }
        }

        return runRemovalFallback {
            try MCPConfigFileEditor.removeCodexEntry(configPath: configPath)
        }
    }

    func runRemovalFallback(_ operation: () throws -> Void) -> MCPRemovalOutcome {
        do {
            try operation()
            return .removedViaFallbackEdit
        } catch {
            return .failed(reason: "\(error)")
        }
    }
}

// MARK: - Claude Desktop

private extension MCPClientInstaller {
    /// Собирает `.mcpb` и открывает его — дальше ведёт нативный диалог самого клиента.
    /// Не зависит от того, найден ли `Claude.app` заранее: `.mcpb` — универсальный формат,
    /// и если приложения на машине ещё нет, macOS сама предложит его поставить.
    func installClaudeDesktop(entry: MCPClientConfigLogic.MCPClientEntry) -> MCPInstallOutcome {
        do {
            let bundleURL = try MCPBundleBuilder.buildBundle(
                entry: entry,
                destinationDirectory: dependencies.bundleDestinationDirectory
            )
            dependencies.desktopBundleOpener.open(bundleURL: bundleURL)
            return .openedDesktopInstaller
        } catch {
            return .failed(reason: "\(error)")
        }
    }
}

// MARK: - Общее

private extension MCPClientInstaller {
    func runFallback(_ operation: () throws -> Void) -> MCPInstallOutcome {
        do {
            try operation()
            return .installedViaFallbackEdit
        } catch {
            return .failed(reason: "\(error)")
        }
    }
}

// MARK: - Запасная правка файла — только когда штатного средства нет

/// Правит конфиг клиента напрямую, когда штатного CLI на машине нет — единственный такой
/// случай во всём проекте, и единственный раз, когда Kekoso пишет в чужой файл состояния
/// сам, а не через штатное средство.
///
/// Атомарность обязательна для обоих форматов: temp-файл в том же каталоге → `fsync` →
/// `rename` поверх цели. При обрыве процесса посередине на диске остаётся либо старое
/// содержимое целиком, либо новое целиком — никогда огрызок, и артефакт незавершённой
/// прошлой попытки (temp-файл под собственным уникальным именем) не влияет на следующую.
enum MCPConfigFileEditor {
    enum EditingError: Error {
        case writeFailed(underlying: Error)
    }

    /// Сливает запись `kekoso` в `mcpServers` существующего (или отсутствующего)
    /// `~/.claude.json`, не трогая ни одного другого поля файла — возвращает итоговое
    /// значение целиком, чтобы вызывающая сторона могла проверить результат без
    /// повторного чтения файла с диска.
    @discardableResult
    static func mergeClaudeCodeEntry(
        entry: MCPClientConfigLogic.MCPClientEntry,
        configPath: String
    ) throws -> MCPValue {
        var root = readExistingObject(atPath: configPath)
        var servers = root["mcpServers"]?.object ?? [:]
        servers[MCPClientConfigLogic.entryName] = MCPClientConfigLogic.claudeCodeEntry(for: entry)
        root["mcpServers"] = .object(servers)

        let merged = MCPValue.object(root)
        let data = try MCPValue.encoder.encode(merged)
        try writeAtomically(data: data, toPath: configPath)
        return merged
    }

    /// Сливает секцию `[mcp_servers.kekoso]` в существующий (или отсутствующий)
    /// `~/.codex/config.toml`, сохраняя все прочие таблицы файла как есть.
    @discardableResult
    static func mergeCodexEntry(
        entry: MCPClientConfigLogic.MCPClientEntry,
        configPath: String
    ) throws -> String {
        let existingTOML = (try? String(contentsOfFile: configPath, encoding: .utf8)) ?? ""
        let ourSection = MCPClientConfigLogic.codexSnippet(for: entry)
        let withoutOurSection = removingSection(named: MCPClientConfigLogic.entryName, from: existingTOML)
        let merged = appending(section: ourSection, to: withoutOurSection)

        guard let data = merged.data(using: .utf8) else {
            throw EditingError.writeFailed(underlying: CocoaError(.fileWriteInapplicableStringEncoding))
        }
        try writeAtomically(data: data, toPath: configPath)
        return merged
    }

    /// Убирает запись `kekoso` из `mcpServers`, не трогая ни одного другого поля файла.
    ///
    /// Ключ `mcpServers` остаётся, даже если стал пустым: он — часть структуры чужого файла,
    /// а не наша, и удалять то, чего мы не создавали, эта функция не вправе.
    @discardableResult
    static func removeClaudeCodeEntry(configPath: String) throws -> MCPValue {
        var root = readExistingObject(atPath: configPath)
        var servers = root["mcpServers"]?.object ?? [:]
        servers.removeValue(forKey: MCPClientConfigLogic.entryName)
        root["mcpServers"] = .object(servers)

        let merged = MCPValue.object(root)
        let data = try MCPValue.encoder.encode(merged)
        try writeAtomically(data: data, toPath: configPath)
        return merged
    }

    /// Убирает секцию `[mcp_servers.kekoso]`, сохраняя все прочие таблицы файла как есть —
    /// той же функцией `removingSection`, которой пользуется слияние, чтобы разбор границ
    /// секции не разошёлся между установкой и снятием.
    @discardableResult
    static func removeCodexEntry(configPath: String) throws -> String {
        let existingTOML = (try? String(contentsOfFile: configPath, encoding: .utf8)) ?? ""
        let withoutOurSection = removingSection(named: MCPClientConfigLogic.entryName, from: existingTOML)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let data = withoutOurSection.data(using: .utf8) else {
            throw EditingError.writeFailed(underlying: CocoaError(.fileWriteInapplicableStringEncoding))
        }
        try writeAtomically(data: data, toPath: configPath)
        return withoutOurSection
    }

    private static func readExistingObject(atPath path: String) -> [String: MCPValue] {
        guard let data = FileManager.default.contents(atPath: path), data.isEmpty == false else { return [:] }
        guard let value = try? MCPValue.decoder.decode(MCPValue.self, from: data), let object = value.object else {
            return [:]
        }
        return object
    }

    /// Убирает уже существующую секцию `[mcp_servers.name]`, если она есть, — иначе
    /// повторная установка дублировала бы таблицу вместо обновления записи на месте.
    private static func removingSection(named name: String, from toml: String) -> String {
        let header = "[mcp_servers.\(name)]"
        var lines = toml.components(separatedBy: "\n")
        guard let headerIndex = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == header }) else {
            return toml
        }

        var sectionEnd = lines.count
        for index in (headerIndex + 1)..<lines.count
        where lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("[") {
            sectionEnd = index
            break
        }
        lines.removeSubrange(headerIndex..<sectionEnd)
        return lines.joined(separator: "\n")
    }

    private static func appending(section: String, to toml: String) -> String {
        let trimmed = toml.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return section }
        return trimmed + "\n\n" + section
    }

    /// Temp пишется под собственным уникальным именем в том же каталоге, что и цель
    /// (обязательное условие атомарного `rename` — оба пути должны быть на одном томе),
    /// затем `fsync`, затем атомарная замена цели. Бэкап оригинала снимается до замены,
    /// пока старое содержимое ещё лежит по исходному пути нетронутым.
    private static func writeAtomically(data: Data, toPath path: String) throws {
        let targetURL = URL(fileURLWithPath: path)
        let directory = targetURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        if FileManager.default.fileExists(atPath: path) {
            let backupPath = path + ".bak"
            try? FileManager.default.removeItem(atPath: backupPath)
            try FileManager.default.copyItem(atPath: path, toPath: backupPath)
        }

        let tempURL = directory.appendingPathComponent(".\(targetURL.lastPathComponent).\(UUID().uuidString).tmp")
        let created = FileManager.default.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        )
        guard created else {
            throw EditingError.writeFailed(underlying: CocoaError(.fileWriteUnknown))
        }

        do {
            let handle = try FileHandle(forWritingTo: tempURL)
            try handle.synchronize()
            try handle.close()
            _ = try FileManager.default.replaceItemAt(targetURL, withItemAt: tempURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw EditingError.writeFailed(underlying: error)
        }
    }
}
