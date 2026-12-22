import Foundation

nonisolated enum RewriteCLI {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static var directories: [String] {
        let local = [".local/bin", ".npm-global/bin", ".volta/bin", ".bun/bin"].map {
            home.appendingPathComponent($0).path
        }
        let inherited = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
            .filter { $0.hasPrefix("/") }.map(String.init)
        return local + ["/opt/homebrew/bin", "/usr/local/bin",
                        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS",
                        "/Applications/Codex.app/Contents/Resources", "/usr/bin", "/bin"] + inherited
    }

    private struct Level: Decodable { let effort: String }
    private struct Model: Decodable {
        let slug: String
        let visibility: String?
        let supportedReasoningLevels: [Level]?
    }
    private struct Cache: Decodable { let models: [Model] }

    static func codexModels() -> [String] { cachedModels().map(\.slug) }

    static func codexEfforts() -> [String: [String]] {
        var result: [String: [String]] = [:]
        for model in cachedModels() {
            result[model.slug] = model.supportedReasoningLevels?.map(\.effort).filter {
                !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "_") }
            }
        }
        return result
    }

    private static func cachedModels() -> [Model] {
        let path = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? home.appendingPathComponent(".codex").path
        let file = URL(fileURLWithPath: path).appendingPathComponent("models_cache.json")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let data = try? Data(contentsOf: file),
              let cache = try? decoder.decode(Cache.self, from: data) else { return [] }
        return cache.models.filter { $0.visibility != "hide" }
    }

    static func executable(_ provider: RewriteProvider) -> URL? {
        let name = provider == .codex ? "codex" : "claude"
        return directories.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    // В отличие от --bare, безопасный режим сохраняет штатный вход в Claude Code.
    private static let claudeSession = ["--safe-mode", "--setting-sources", ""]

    static func arguments(_ mode: DictationMode, usingAPIKey: Bool = false) -> [String] {
        let model = mode.modelID.isEmpty ? [] : ["--model", mode.modelID]
        if mode.provider == .codex {
            let effort = mode.effort.map { ["-c", "model_reasoning_effort=\"\($0)\""] } ?? []
            return ["exec", "--ephemeral", "--ignore-user-config", "--ignore-rules", "--skip-git-repo-check",
                    "--sandbox", "read-only", "--disable", "shell_tool", "--disable", "apps",
                    "--disable", "plugins", "--no-subagents", "-c", "web_search=\"disabled\"", "--json"]
                + model + effort + ["-"]
        }
        let auth = usingAPIKey ? ["--bare"] : claudeSession
        return auth + ["--print", "--no-session-persistence", "--tools", "", "--strict-mcp-config",
                "--disable-slash-commands", "--output-format", "json", "--max-turns", "1"] + model
            + (mode.effort.map { ["--effort", $0] } ?? [])
    }

    /// Обе команды могут писать диагностику и события. Вставлять можно только финальный ответ.
    static func output(_ data: Data, provider: RewriteProvider) throws -> String {
        if provider == .claude {
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["is_error"] as? Bool == false, json["subtype"] as? String == "success",
                  let text = json["result"] as? String else { throw RewriteFailure.invalidResult }
            return text
        }
        return try codexOutput(data)
    }

    private static func codexOutput(_ data: Data) throws -> String {
        var result: String?
        var completed = false
        for line in data.split(separator: 10) {
            guard let event = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = event["type"] as? String else { throw RewriteFailure.invalidResult }
            if type == "turn.failed" { throw RewriteFailure.invalidResult }
            if type == "turn.completed" { completed = true }
            if type == "item.completed", let item = event["item"] as? [String: Any] {
                switch item["type"] as? String {
                case "agent_message": result = item["text"] as? String
                case "reasoning": continue
                default: throw RewriteFailure.invalidResult
                }
            }
        }
        guard completed, let result else { throw RewriteFailure.invalidResult }
        return result
    }

    /// Анонимные файлы убирают текст из аргументов процесса и исключают блокировку на полном pipe.
    static func run(_ text: String, mode: DictationMode, key: String? = nil) async throws -> String {
        guard let binary = executable(mode.provider) else { throw RewriteFailure.missingCLI }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = try anonymousFile(folder.appendingPathComponent("in"))
        let response = try anonymousFile(folder.appendingPathComponent("out"))
        try input.write(contentsOf: Data((mode.instruction + "\n\nDictation:\n" + text).utf8))
        try input.seek(toOffset: 0)
        let status = try await launch(binary, provider: mode.provider, folder: folder,
                                      arguments: arguments(mode, usingAPIKey: key != nil),
                                      key: key, input: input, response: response, seconds: 35)
        guard status == 0 else { throw RewriteFailure.unavailable }
        try response.seek(toOffset: 0)
        return try output(response.readToEnd() ?? Data(), provider: mode.provider)
    }

    static func accountArguments(_ provider: RewriteProvider, login: Bool) -> [String] {
        switch provider {
        case .claude: claudeSession + ["auth", login ? "login" : "status"]
        case .codex: login ? ["login"] : ["login", "status"]
        default: []
        }
    }

    /// Браузер и локальный обратный вызов принадлежат самому CLI. Даже при проверке
    /// не читаем вывод команды — там могут быть почта и часть ключа.
    static func account(_ provider: RewriteProvider, login: Bool) async throws -> Bool {
        guard provider.usesCLI, let binary = executable(provider) else { throw RewriteFailure.missingCLI }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let status = try await launch(binary, provider: provider, folder: folder,
                                      arguments: accountArguments(provider, login: login),
                                      seconds: login ? 180 : 8)
        if login {
            guard status == 0 else { throw RewriteFailure.unavailable }
            return try await account(provider, login: false)
        }
        guard status == 0 || status == 1 else { throw RewriteFailure.unavailable }
        return status == 0
    }

    private static func launch(
        _ binary: URL, provider: RewriteProvider, folder: URL, arguments: [String],
        key: String? = nil, input: FileHandle = .nullDevice, response: FileHandle = .nullDevice, seconds: Int
    ) async throws -> Int32 {
        let process = Process()
        process.executableURL = binary
        process.currentDirectoryURL = folder
        // В частности, не наследуем переопределения адресов API и ключи других провайдеров.
        var environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL"].contains($0.key)
        }
        if provider == .codex { environment["CODEX_HOME"] = ProcessInfo.processInfo.environment["CODEX_HOME"] }
        environment["PATH"] = directories.joined(separator: ":")
        if provider == .claude, let key { environment["ANTHROPIC_API_KEY"] = key }
        process.environment = environment
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = response
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        do {
            while process.isRunning {
                guard ContinuousClock.now < deadline else { throw RewriteFailure.timeout }
                try await Task.sleep(for: .milliseconds(50))
            }
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
        return process.terminationStatus
    }

    private static func anonymousFile(_ url: URL) throws -> FileHandle {
        try Data().write(to: url)
        let handle = try FileHandle(forUpdating: url)
        try FileManager.default.removeItem(at: url)
        return handle
    }
}
