//
//  MCPClientCommandReader.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Читает `command` уже существующей записи `kekoso` из конфига клиента на диске — общий код
/// для самолечения пути (`MCPPathHealing`) и карточки клиента в разделе MCP
/// (`MCPClientCardView`, вызывается из `MCPView`), чтобы разбор `~/.claude.json` и
/// `~/.codex/config.toml` не жил в двух местах одновременно.
///
/// Claude Desktop сюда не входит: у него нет редактируемого файла конфига, только
/// `.mcpb`-манифест, который человек устанавливает через нативный диалог заново при каждой
/// установке (см. `MCPClientInstaller.installClaudeDesktop`) — сверять на диске нечего,
/// и для него `existingCommand(for:)` всегда возвращает `nil`.
enum MCPClientCommandReader {
    /// Существующая команда клиента по его настоящему пути конфига (`MCPClientKind.configPath`).
    static func existingCommand(for kind: MCPClientKind) -> String? {
        existingCommand(for: kind, configPath: kind.configPath)
    }

    /// Та же проверка с явно переданным путём — используется тестами и `MCPPathHealing`,
    /// у которого путь к конфигу инжектирован, а не взят из `MCPClientKind.configPath`.
    static func existingCommand(for kind: MCPClientKind, configPath: String) -> String? {
        switch kind {
        case .claudeCode:
            return claudeCodeCommand(atPath: configPath)
        case .codex:
            return codexCommand(atPath: configPath)
        case .claudeDesktop:
            return nil
        }
    }

    /// `nil`, если файла нет, он пуст, не парсится как JSON, либо в нём нет записи `kekoso` —
    /// все эти случаи неотличимы от «установки не было».
    static func claudeCodeCommand(atPath path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path), data.isEmpty == false,
              let root = try? MCPValue.decoder.decode(MCPValue.self, from: data),
              let existingEntry = root["mcpServers"]?[MCPClientConfigLogic.entryName] else {
            return nil
        }
        return MCPClientConfigLogic.claudeCodeCommand(from: existingEntry)
    }

    /// `nil`, если файла нет либо в нём нет секции `[mcp_servers.kekoso]`.
    static func codexCommand(atPath path: String) -> String? {
        guard let toml = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        return MCPClientConfigLogic.codexCommand(in: toml)
    }
}
