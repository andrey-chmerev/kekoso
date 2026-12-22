//
//  MCPClientLocator.swift
//  Kekoso
//

import AppKit
import Foundation
import KekosoMCPKit

/// Итог поиска одного ИИ-клиента (`MCPClientKind`) на этой машине.
///
/// Два случая, а не опциональный путь: раздел, показывающий карточку клиента, обязан
/// честно показать «не найден» (R24), а не пустую строку и не бросить ошибку — отсутствие
/// клиента на машине такое же законное состояние, как и его наличие.
enum MCPClientLocation: Sendable, Equatable {
    /// Клиент не найден ни по одному известному пути установки и ни по одному bundle id.
    case notFound
    /// Клиент найден; путь уже резолвлен до настоящего файла — если кандидатный путь
    /// оказался симлинком, здесь лежит то, на что он указывает, а не сам симлинк.
    case found(path: String)
}

/// Проверка файловой системы за протоколом — в продакшене её держит `FileManager`, в тестах
/// её держит фейк в памяти. Без этого шва тест поиска клиента был бы завязан на то, что
/// реально стоит на диске машины, где выполняется сьют, и падал бы на чистой машине CI.
protocol MCPClientFileChecking: Sendable {
    /// Существует ли файл (или каталог, или симлинк) по этому пути.
    func fileExists(atPath path: String) -> Bool

    /// Резолвит путь до настоящего файла, если это симлинк; для обычного файла возвращает
    /// его же — вызывающая сторона не обязана заранее знать, симлинк перед ней или нет.
    func resolvedPath(atPath path: String) -> String
}

/// Реальная проверка через `FileManager` и `URL.resolvingSymlinksInPath()`.
struct SystemMCPClientFileChecker: MCPClientFileChecking {
    func fileExists(atPath path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    func resolvedPath(atPath path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}

/// Поиск установленного приложения по bundle id — за протоколом по той же причине, что и
/// `MCPClientFileChecking`: `NSWorkspace` отвечает по Launch Services живой машины, а тест
/// обязан подставлять свой ответ, а не зависеть от того, что стоит в `/Applications` у того,
/// кто запускает сьют.
protocol MCPClientBundleLocating: Sendable {
    /// Путь до `.app`, зарегистрированного в Launch Services под этим bundle id, или `nil`.
    func applicationPath(bundleIdentifier: String) -> String?
}

/// Реальный поиск через `NSWorkspace.urlForApplication(withBundleIdentifier:)` — единственный
/// API, отвечающий на вопрос «стоит ли это приложение», не читая `PATH` и не завися от того,
/// в какую копию `/Applications` человек его перетащил.
struct WorkspaceMCPClientBundleLocator: MCPClientBundleLocating {
    func applicationPath(bundleIdentifier: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)?.path
    }
}

/// Известные точки входа для каждого клиента — все зашиты явно, ни одна не читается из
/// переменных окружения процесса.
///
/// Почему не через `PATH`: GUI-процесс Kekoso получает `PATH`, урезанный `launchd` до
/// системного минимума (подтверждено `launchctl getenv PATH` на реальной машине — пусто),
/// поэтому `claude`/`codex`, установленные в `~/.local/bin` или через Homebrew, в нём
/// попросту отсутствуют. Поиск через подпроцесс `which` унаследовал бы ту же пустоту —
/// единственный работающий способ - перебор конкретных путей установки и bundle id.
private nonisolated enum MCPClientSearchPlan {
    /// Пути, где обычно лежит CLI `claude` Claude Code — как правило симлинк на настоящий
    /// бинарник внутри npm-пакета или Homebrew-ячейки, резолвится отдельно после нахождения.
    static func claudeCodeCandidatePaths(home: String) -> [String] {
        [
            "\(home)/.local/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude"
        ]
    }

    /// Bundle id Claude Desktop — подтверждено `mdls -name kMDItemCFBundleIdentifier` на
    /// установленной копии `/Applications/Claude.app`.
    static let claudeDesktopBundleIdentifier = "com.anthropic.claudefordesktop"

    /// Bundle id ChatGPT desktop — да, `com.openai.codex`, а не `com.openai.chatgpt`:
    /// подтверждено на установленной копии `/Applications/ChatGPT.app`. Внутри бандла лежит
    /// CLI `codex`, и это то, что нам нужно найти, а не витрина ChatGPT сама по себе.
    static let codexBundleIdentifier = "com.openai.codex"

    /// Путь к CLI `codex` внутри бандла ChatGPT, относительно корня `.app` — подтверждено
    /// на установленной копии.
    static let codexCLIRelativePathInsideBundle = "Contents/Resources/codex"
}

/// Поиск ИИ-клиентов на этой машине, чтобы предложить прописать в них MCP-сервер Kekoso.
protocol MCPClientLocating: Sendable {
    func locate(_ kind: MCPClientKind) -> MCPClientLocation
}

/// Ищет три клиента из `MCPClientKind` по bundle id и перебору известных путей установки,
/// никогда через `PATH` (см. `MCPClientSearchPlan`).
///
/// Codex CLI и ChatGPT desktop сводятся к одному случаю `MCPClientKind.codex` уже на уровне
/// самого перечисления (см. `KekosoMCPKit/MCPClientKind.swift`) — обе поверхности читают
/// один и тот же `~/.codex/config.toml`, и заводить для ChatGPT desktop отдельную запись
/// значило бы дать человеку два переключателя ради одного файла конфига. Здесь этот выбор
/// проявляется как единственный путь поиска: ищем не приложение ChatGPT само по себе, а CLI
/// `codex`, спрятанный внутри его бандла — если бандл есть, а CLI внутри нет, клиента считаем
/// не найденным.
struct MCPClientLocator: MCPClientLocating {
    private let claudeCodeCandidatePaths: [String]
    private let fileChecker: MCPClientFileChecking
    private let bundleLocator: MCPClientBundleLocating

    /// В продакшене — реальные пути от `NSHomeDirectory()` и реальные `FileManager`/
    /// `NSWorkspace`; в тестах — список путей и фейки, полностью подставленные тестом.
    /// `claudeCodeCandidatePaths` — параметр, а не значение, вычисленное внутри инициализатора
    /// из окружения процесса: это и есть структурная гарантия того, что `PATH` в поиске
    /// не участвует ни при каких условиях.
    init(
        claudeCodeCandidatePaths: [String] = MCPClientSearchPlan.claudeCodeCandidatePaths(home: NSHomeDirectory()),
        fileChecker: MCPClientFileChecking = SystemMCPClientFileChecker(),
        bundleLocator: MCPClientBundleLocating = WorkspaceMCPClientBundleLocator()
    ) {
        self.claudeCodeCandidatePaths = claudeCodeCandidatePaths
        self.fileChecker = fileChecker
        self.bundleLocator = bundleLocator
    }

    func locate(_ kind: MCPClientKind) -> MCPClientLocation {
        switch kind {
        case .claudeCode:
            return locateByCandidatePaths(claudeCodeCandidatePaths)
        case .claudeDesktop:
            return locateByBundleIdentifier(MCPClientSearchPlan.claudeDesktopBundleIdentifier)
        case .codex:
            return locateCodex()
        }
    }

    /// Первый существующий путь из списка кандидатов, резолвленный до настоящего файла.
    private func locateByCandidatePaths(_ candidatePaths: [String]) -> MCPClientLocation {
        for path in candidatePaths where fileChecker.fileExists(atPath: path) {
            return .found(path: fileChecker.resolvedPath(atPath: path))
        }
        return .notFound
    }

    private func locateByBundleIdentifier(_ bundleIdentifier: String) -> MCPClientLocation {
        guard let path = bundleLocator.applicationPath(bundleIdentifier: bundleIdentifier) else {
            return .notFound
        }
        return .found(path: fileChecker.resolvedPath(atPath: path))
    }

    /// Приложение ChatGPT само по себе недостаточно — искомый клиент это CLI `codex` внутри
    /// него, поэтому наличие бандла без CLI внутри всё равно даёт `notFound`.
    private func locateCodex() -> MCPClientLocation {
        let bundleIdentifier = MCPClientSearchPlan.codexBundleIdentifier
        guard let bundlePath = bundleLocator.applicationPath(bundleIdentifier: bundleIdentifier) else {
            return .notFound
        }
        let cliPath = "\(bundlePath)/\(MCPClientSearchPlan.codexCLIRelativePathInsideBundle)"
        guard fileChecker.fileExists(atPath: cliPath) else {
            return .notFound
        }
        return .found(path: fileChecker.resolvedPath(atPath: cliPath))
    }
}
