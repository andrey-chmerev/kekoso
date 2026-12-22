//
//  MCPClientConfigLogic.swift
//  KekosoMCPKit
//

import Foundation

/// Генерация точного конфига `kekoso-mcp` для трёх ИИ-клиентов и сравнение его с тем, что уже
/// лежит на диске — чистая логика без файлового ввода-вывода: чтение и запись остаются
/// на стороне `Shell`, здесь только решения.
///
/// Сравнение важнее генерации, и вот почему. `~/.claude.json` — это 74 КБ живого состояния
/// CLI (проекты, история, кэши), у которого уже есть известный куст багов о порче из-за
/// неатомарной read-modify-write. Молча переписать там чужую запись — значит сломать человеку
/// рабочий инструмент, который к Kekoso отношения не имеет. Поэтому исходов не два («есть» /
/// «нет»), а больше: запись с именем `kekoso`, которая не наша, обязана **остановить**
/// установку, а не молча решиться в нашу пользу (AC20) — и то же самое верно для Codex
/// и Claude Desktop, у которых конфиг проще, но цена молчаливой перезаписи та же.
///
/// Планка «показать точный конфиг до записи» задана SEP-1024 (статус Final): клиент,
/// поддерживающий установку в один клик, обязан показать точную команду без усечения и
/// получить явное согласие. Kekoso не клиент MCP, но стоит по ту же сторону границы —
/// поэтому генерация сниппета обязана работать даже тогда, когда ни один клиент на машине
/// не найден (R26): человеку нужно что скопировать руками, а не сообщение «клиент не найден».
public nonisolated enum MCPClientConfigLogic {
    /// Имя, под которым Kekoso всегда регистрируется у всех трёх клиентов. Единое имя —
    /// чтобы сравнение (см. `compareInstallation`) искало ровно один ключ в каждом формате.
    public static let entryName = "kekoso"

    /// Имя бинарника хелпера. По нему запись опознаётся как наша даже тогда, когда путь
    /// к нему изменился (см. `InstallationStatus.stalePath`) — приложение могло переехать
    /// в другой `/Applications`, обновиться на новый том или быть переустановлено Setapp'ом,
    /// и это не делает старую запись чужой.
    public static let helperBinaryName = "kekoso-mcp"
}

// MARK: - Запись клиента

public extension MCPClientConfigLogic {
    /// То, что мы хотим видеть в конфиге клиента: команда и необязательные аргументы.
    /// Транспорт для всех трёх клиентов — stdio, это свойство самого хелпера, а не выбор
    /// на стороне конфига, поэтому в модели поля транспорта нет вовсе — его подставляют
    /// только функции генерации конкретного формата.
    struct MCPClientEntry: Sendable, Equatable {
        public let command: String
        public let args: [String]

        /// Приватный, а не `public`, — единственный вход сюда обязан пройти через
        /// `makeEntry(helperPath:args:)` и его проверку на абсолютность пути.
        fileprivate init(command: String, args: [String]) {
            self.command = command
            self.args = args
        }
    }

    /// Единственный способ получить `MCPClientEntry` — и он же граница, которая делает
    /// относительный путь непредставимым в конфиге клиента. Относительный путь в конфиге
    /// клиента не работает: рабочая директория, из которой клиент запустит хелпер, нам
    /// не подконтрольна и от клиента к клиенту разная, поэтому единственный путь, который
    /// гарантированно резолвится всегда, — абсолютный.
    static func makeEntry(helperPath: String, args: [String] = []) -> MCPClientEntry? {
        guard helperPath.hasPrefix("/") else { return nil }
        return MCPClientEntry(command: helperPath, args: args)
    }
}

// MARK: - Сравнение с уже существующей записью

public extension MCPClientConfigLogic {
    /// Исход сравнения нашей записи с тем, что уже лежит в конфиге клиента под именем
    /// `kekoso`. Четыре случая, а не два, потому что «запись с этим именем есть» само по
    /// себе не отвечает на главный вопрос — наша она или чужая.
    enum InstallationStatus: Sendable, Equatable {
        /// Записи с именем `kekoso` в конфиге клиента нет вовсе.
        case notInstalled
        /// Наша запись, путь совпадает — AC19: ничего не переписывается, статус
        /// «уже установлено».
        case upToDate
        /// Наша запись (хелпер тот же), но её `command` указывает на путь, которого сейчас
        /// нет — приложение переехало. Это случай «наша запись устарела», а не «чужая
        /// запись»: обновить путь безопасно и ожидаемо, спрашивать не о чем.
        case stalePath(previousCommand: String)
        /// Запись с именем `kekoso` существует, но её `command` не похож на наш хелпер —
        /// AC20: имя когда-то заняли под другой инструмент. Не перезаписывать молча —
        /// предложить другое имя или отмену установки.
        case foreignEntry(existingCommand: String)
    }

    /// Сравнивает `command` уже существующей записи (`nil`, если записи с именем `kekoso`
    /// нет вовсе) с нашей. Разбор и чтение файла конфига остаются на стороне вызывающего —
    /// сюда приходит уже извлечённое значение поля `command`, а не сырой JSON/TOML.
    static func compareInstallation(existingCommand: String?, ourEntry: MCPClientEntry) -> InstallationStatus {
        guard let existingCommand else { return .notInstalled }
        guard isOurHelper(command: existingCommand) else {
            return .foreignEntry(existingCommand: existingCommand)
        }
        if existingCommand == ourEntry.command {
            return .upToDate
        }
        return .stalePath(previousCommand: existingCommand)
    }

    /// Опознаёт хелпер по имени бинарника в хвосте пути, а не по всему пути целиком — иначе
    /// переезд приложения (изменение всего, что стоит перед именем файла) выглядел бы как
    /// чужая запись вместо устаревшего пути.
    private static func isOurHelper(command: String) -> Bool {
        (command as NSString).lastPathComponent == helperBinaryName
    }
}

// MARK: - Сниппет на клиента

public extension MCPClientConfigLogic {
    /// Точный текст, который человек может вставить в конфиг клиента руками — работает
    /// независимо от того, найден ли клиент на машине (R26).
    static func snippetText(for kind: MCPClientKind, entry: MCPClientEntry) -> String {
        switch kind {
        case .claudeCode:
            return claudeCodeSnippetText(for: entry)
        case .codex:
            return codexSnippet(for: entry)
        case .claudeDesktop:
            return claudeDesktopManifestText(for: entry)
        }
    }
}

// MARK: - Claude Code (`~/.claude.json`, JSON-объект в `mcpServers`)

public extension MCPClientConfigLogic {
    /// Объект записи `kekoso` для `mcpServers`. `type: "stdio"` — явно, а не по умолчанию:
    /// Claude Code различает stdio- и http-серверы по этому полю, и его отсутствие не
    /// эквивалентно stdio для всех версий клиента.
    static func claudeCodeEntry(for entry: MCPClientEntry) -> MCPValue {
        var fields: [String: MCPValue] = [
            "command": .string(entry.command),
            "type": "stdio"
        ]
        if !entry.args.isEmpty {
            fields["args"] = .array(entry.args.map { .string($0) })
        }
        return .object(fields)
    }

    static func claudeCodeSnippetText(for entry: MCPClientEntry) -> String {
        encodeMCPValueToText(claudeCodeEntry(for: entry))
    }

    /// Достаёт `command` из уже разобранного объекта записи `mcpServers.kekoso` —
    /// используется вызывающим кодом, который сам прочитал и распарсил `~/.claude.json`,
    /// нашёл в нём поле `kekoso` и передаёт сюда только это значение.
    static func claudeCodeCommand(from existingEntry: MCPValue) -> String? {
        existingEntry["command"]?.string
    }
}

// MARK: - Codex / ChatGPT desktop (`~/.codex/config.toml`, секция `[mcp_servers.kekoso]`)

public extension MCPClientConfigLogic {
    /// TOML-секция для конфига Codex. Обе поверхности (Codex CLI и ChatGPT desktop) читают
    /// один и тот же файл — отдельного формата для ChatGPT desktop нет и не нужно.
    static func codexSnippet(for entry: MCPClientEntry) -> String {
        var lines = ["[mcp_servers.\(entryName)]", "command = \(tomlQuoted(entry.command))"]
        if !entry.args.isEmpty {
            let argsList = entry.args.map(tomlQuoted).joined(separator: ", ")
            lines.append("args = [\(argsList)]")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Ищет секцию `[mcp_servers.{entryName}]` внутри произвольного `config.toml` и достаёт
    /// из неё `command` — используется и для разбора собственного сгенерированного сниппета
    /// (проверка «без потерь»), и для чтения `command` уже существующей записи из живого
    /// конфига Codex, где помимо нашей секции могут быть другие таблицы.
    static func codexCommand(named name: String = entryName, in toml: String) -> String? {
        parseCodexTable(named: name, in: toml)?.command
    }

    /// Полный разбор секции: команда и аргументы — нужен тесту на round-trip без потерь.
    static func parseCodexTable(named name: String, in toml: String) -> (command: String?, args: [String])? {
        let header = "[mcp_servers.\(name)]"
        let lines = toml.components(separatedBy: "\n")
        guard let headerIndex = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == header }) else {
            return nil
        }

        var command: String?
        var args: [String] = []
        for line in lines[(headerIndex + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { break }
            guard trimmed.isEmpty == false, trimmed.hasPrefix("#") == false else { continue }
            guard let equalsIndex = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[trimmed.startIndex..<equalsIndex].trimmingCharacters(in: .whitespaces)
            let rawValue = trimmed[trimmed.index(after: equalsIndex)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "command": command = tomlUnquoted(rawValue)
            case "args": args = tomlStringArray(rawValue)
            default: continue
            }
        }
        return (command, args)
    }

    /// Экранирует `\` и `"` — единственные символы, которые ломают базовую TOML-строку
    /// в кавычках. Многострочные и литеральные строки TOML этому модулю не нужны: обе
    /// стороны секции — путь к бинарнику и его аргументы, ни один из них не многострочный.
    private static func tomlQuoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func tomlUnquoted(_ value: String) -> String {
        guard value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 else { return value }
        let inner = value.dropFirst().dropLast()
        return inner
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    private static func tomlStringArray(_ value: String) -> [String] {
        guard value.hasPrefix("["), value.hasSuffix("]") else { return [] }
        let inner = value.dropFirst().dropLast()
        guard inner.trimmingCharacters(in: .whitespaces).isEmpty == false else { return [] }
        return inner
            .split(separator: ",")
            .map { tomlUnquoted($0.trimmingCharacters(in: .whitespaces)) }
    }
}

// MARK: - Claude Desktop (manifest `.mcpb`)

public extension MCPClientConfigLogic {
    /// Версия манифеста `.mcpb`, зафиксированная в задаче — не версия самого Kekoso.
    static let mcpbManifestVersion = "0.3"

    /// Манифест `.mcpb`. Транспорт — только stdio через `command`/`args`: поля `url`
    /// и `"type": "http"` здесь писать нельзя ни при каких условиях — Claude Desktop,
    /// встретив такую запись, вырезает всю секцию `mcpServers` целиком, а не только эту
    /// запись, и это задокументированное поведение клиента, а не гипотетический риск.
    static func claudeDesktopManifest(for entry: MCPClientEntry) -> MCPValue {
        var mcpConfigFields: [String: MCPValue] = [
            "command": .string(entry.command),
            "type": "stdio"
        ]
        if !entry.args.isEmpty {
            mcpConfigFields["args"] = .array(entry.args.map { .string($0) })
        }

        return .object([
            "manifest_version": .string(mcpbManifestVersion),
            "name": .string(entryName),
            "server": .object([
                "type": "binary",
                "mcp_config": .object(mcpConfigFields)
            ])
        ])
    }

    static func claudeDesktopManifestText(for entry: MCPClientEntry) -> String {
        encodeMCPValueToText(claudeDesktopManifest(for: entry))
    }

    /// Достаёт `command` из `server.mcp_config` уже разобранного манифеста — для сравнения
    /// с тем, что установлено у человека сейчас.
    static func claudeDesktopCommand(from existingManifest: MCPValue) -> String? {
        existingManifest["server"]?["mcp_config"]?["command"]?.string
    }
}

// MARK: - Общее

private extension MCPClientConfigLogic {
    /// `MCPValue.encoder` кодирует в `Data`; строку из неё берём через `String(data:encoding:)`,
    /// а не `String(decoding:as:)` — тот молча заменяет некорректные байты вместо явного `nil`.
    /// JSON от собственного кодировщика всегда валиден в UTF-8, поэтому пустая строка здесь
    /// недостижима на практике, но недостижимость — не повод писать в это место force unwrap.
    static func encodeMCPValueToText(_ value: MCPValue) -> String {
        guard let data = try? MCPValue.encoder.encode(value), let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }
}
