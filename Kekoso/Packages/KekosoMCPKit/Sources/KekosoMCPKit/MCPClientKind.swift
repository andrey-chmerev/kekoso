//
//  MCPClientKind.swift
//  KekosoMCPKit
//

import Foundation

/// Три ИИ-клиента, чьи локальные конфиги раздел Settings умеет прописывать за человека.
///
/// Ровно три, а не произвольный список строк, потому что у каждого — свой формат файла
/// (`MCPClientConfigLogic` знает генерацию и разбор для каждого): JSON-объект внутри
/// `mcpServers` у Claude Code, TOML-секция у Codex/ChatGPT desktop (обе поверхности читают
/// один и тот же `~/.codex/config.toml` — отдельного случая для ChatGPT desktop не заводим),
/// manifest `.mcpb` у Claude Desktop. Закрытый набор случаев компилятор проверяет через
/// exhaustive `switch` в местах генерации — забытый клиент не соберётся, а не тихо пропустится.
public nonisolated enum MCPClientKind: String, Sendable, CaseIterable, Codable {
    case claudeCode
    case claudeDesktop
    case codex
}

public extension MCPClientKind {
    /// Имя, которое человек видит в UI раздела — по-русски, потому что весь Shell на русском.
    var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .claudeDesktop: return "Claude Desktop"
        case .codex: return "Codex / ChatGPT desktop"
        }
    }

    /// Почему у этого клиента запись нельзя снять из Kekoso — `nil`, если можно.
    ///
    /// Живёт здесь, рядом с `configPath` и `displayName`, а не в установщике и не во вьюхе:
    /// текст нужен обоим — установщик возвращает его исходом `manualOnly`, карточка показывает
    /// подписью, — и две копии разъехались бы ровно тогда, когда Claude Desktop поменяет
    /// расположение своих настроек.
    var manualRemovalNote: String? {
        switch self {
        case .claudeCode, .codex:
            return nil
        case .claudeDesktop:
            return "Claude Desktop installs Kekoso as an extension through its own dialog, and " +
                "only it can remove one: open Claude Desktop → Settings → Extensions and remove " +
                "Kekoso there."
        }
    }

    /// Абсолютный путь к файлу конфига этого клиента на диске текущего пользователя.
    ///
    /// Для Claude Desktop это не файл, который редактируют построчно, а каталог, куда
    /// раскладывается `.mcpb`-манифест при установке расширения — но путь всё равно нужен,
    /// чтобы показать человеку, куда именно уйдёт файл, если он решит установить его руками.
    var configPath: String {
        let home = NSHomeDirectory()
        switch self {
        case .claudeCode:
            return "\(home)/.claude.json"
        case .claudeDesktop:
            return "\(home)/Library/Application Support/Claude/Claude Extensions"
        case .codex:
            return "\(home)/.codex/config.toml"
        }
    }
}
