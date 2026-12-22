//
//  MCPPathHealing.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Чинит расхождение между записью `kekoso`, уже лежащей в конфиге клиента, и фактическим
/// путём к хелперу, ничего сверх этого не делая (R28, AC15).
///
/// Приложение вправе переехать — из `~/Downloads` в `/Applications`, из `/Applications`
/// в `/Applications/Setapp/`, на новый том — и записанный когда-то абсолютный путь тогда
/// указывает в пустоту. Чинить его безопасно ровно в одном случае: запись уже наша
/// (`MCPClientConfigLogic.InstallationStatus.stalePath`, хелпер опознаётся по имени
/// бинарника в хвосте пути) — тогда путь обновляется на месте, тем же атомарным писателем,
/// что и штатная установка (`MCPConfigFileEditor`).
///
/// Всё остальное этот тип обязан оставить как есть: `.notInstalled` — установки не было,
/// заводить её на старте значило бы молча прописаться в чужой конфиг без действия человека,
/// что запрещено тем же R28; `.foreignEntry` — имя `kekoso` когда-то заняли под другой
/// инструмент, и это не наша запись, чтобы её трогать; `.upToDate` — путь уже верный, и
/// переписывать файл ради этого — лишний шанс его испортить без всякой пользы.
///
/// Claude Desktop в этот тип не входит: у него нет редактируемого файла конфига, только
/// `.mcpb`-манифест, который человек устанавливает через нативный диалог заново при каждой
/// установке (см. `MCPClientInstaller.installClaudeDesktop`) — сверять в нём нечего.
struct MCPPathHealing {
    /// Итог самолечения одного клиента.
    enum Outcome: Sendable, Equatable {
        /// Путь был устаревшим и обновлён на месте.
        case healed(previousCommand: String)
        /// Путь уже совпадает с фактическим — файл не тронут.
        case alreadyUpToDate
        /// Записи `kekoso` в конфиге нет — чинить нечего, и заводить её здесь не будем.
        case notInstalled
        /// Запись `kekoso` есть, но принадлежит не нам — не трогаем вовсе.
        case foreignEntry
        /// Путь к хелперу оказался не абсолютным, либо запись файла не удалась.
        case failed(reason: String)
    }

    /// Все зависимости явно перечислены — та же структурная гарантия, что и у
    /// `MCPClientInstaller.Dependencies`: тест не может случайно задеть реальный
    /// `~/.claude.json` или `~/.codex/config.toml` разработчика.
    struct Dependencies {
        let claudeCodeConfigPath: String
        let codexConfigPath: String
        let helperPath: String
    }

    private let dependencies: Dependencies

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    /// Продакшен-конструктор: реальные пути `~/.claude.json` и `~/.codex/config.toml`.
    init(helperPath: String) {
        self.init(dependencies: Dependencies(
            claudeCodeConfigPath: MCPClientKind.claudeCode.configPath,
            codexConfigPath: MCPClientKind.codex.configPath,
            helperPath: helperPath
        ))
    }

    /// Чинит оба клиента с редактируемым файлом конфига и возвращает итог по каждому —
    /// вызывающая сторона (старт приложения) сама решает, логировать ли результат.
    @discardableResult
    func healAll() -> [MCPClientKind: Outcome] {
        [.claudeCode: healClaudeCode(), .codex: healCodex()]
    }
}

// MARK: - Claude Code

private extension MCPPathHealing {
    func healClaudeCode() -> Outcome {
        guard let entry = MCPClientConfigLogic.makeEntry(helperPath: dependencies.helperPath) else {
            return .failed(reason: "Путь к хелперу не абсолютный: \(dependencies.helperPath)")
        }

        let existingCommand = readClaudeCodeCommand()
        return heal(entry: entry, existingCommand: existingCommand) {
            try MCPConfigFileEditor.mergeClaudeCodeEntry(entry: entry, configPath: dependencies.claudeCodeConfigPath)
        }
    }

    /// `nil`, если файла нет, он пуст, не парсится как JSON, либо в нём нет записи `kekoso` —
    /// все эти случаи неотличимы от «установки не было» с точки зрения самолечения. Разбор
    /// самого файла — общий с карточкой клиента в разделе MCP (`MCPClientCommandReader`),
    /// чтобы чтение `~/.claude.json` не жило в двух местах одновременно.
    func readClaudeCodeCommand() -> String? {
        MCPClientCommandReader.claudeCodeCommand(atPath: dependencies.claudeCodeConfigPath)
    }
}

// MARK: - Codex / ChatGPT desktop

private extension MCPPathHealing {
    func healCodex() -> Outcome {
        guard let entry = MCPClientConfigLogic.makeEntry(helperPath: dependencies.helperPath) else {
            return .failed(reason: "Путь к хелперу не абсолютный: \(dependencies.helperPath)")
        }

        let existingCommand = readCodexCommand()
        return heal(entry: entry, existingCommand: existingCommand) {
            try MCPConfigFileEditor.mergeCodexEntry(entry: entry, configPath: dependencies.codexConfigPath)
        }
    }

    /// `nil`, если файла нет либо в нём нет секции `[mcp_servers.kekoso]`. Разбор общий
    /// с `MCPClientCommandReader` по той же причине, что и у Claude Code выше.
    func readCodexCommand() -> String? {
        MCPClientCommandReader.codexCommand(atPath: dependencies.codexConfigPath)
    }
}

// MARK: - Общее

private extension MCPPathHealing {
    /// Общий разбор `InstallationStatus`, одинаковый для обоих клиентов: только
    /// `.stalePath` приводит к записи на диск, все прочие исходы файл не трогают.
    func heal(
        entry: MCPClientConfigLogic.MCPClientEntry,
        existingCommand: String?,
        merge: () throws -> Void
    ) -> Outcome {
        switch MCPClientConfigLogic.compareInstallation(existingCommand: existingCommand, ourEntry: entry) {
        case .notInstalled:
            return .notInstalled
        case .upToDate:
            return .alreadyUpToDate
        case .foreignEntry:
            return .foreignEntry
        case .stalePath(let previousCommand):
            do {
                try merge()
                return .healed(previousCommand: previousCommand)
            } catch {
                return .failed(reason: "\(error)")
            }
        }
    }
}
