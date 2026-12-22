import Foundation
import KekosoMCPKit

@MainActor
struct MCPProfileTools: MCPToolHandling {
    let modes: DictationModes
    let preferences: AppPreferences
    let queue: MCPConfirmationQueue?
    var configurationFailure: (RewriteProvider) -> RewriteFailure? = { _ in nil }
    var shortcutsChanged: () -> Void = {}

    func canHandle(tool: String) -> Bool {
        MCPToolCatalogue.profileTools.contains { $0.name == tool }
    }

    func run(
        _ request: MCPWireRequest, progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        guard preferences.mcpProfileAccess else {
            return .denied(.disabled("Enable ‘Let agents manage dictation profiles’ in Kekoso → MCP."))
        }
        do {
            let args = try arguments(request)
            let levels = RewriteCLI.codexEfforts()
            let payload: MCPValue
            switch request.tool {
            case "profiles_list":
                payload = .object([
                    "profiles": .array(modes.profiles.map { describe($0, levels) }),
                    "codex_models": .object(levels.mapValues { .array($0.map(MCPValue.string)) }),
                    "settings": settings
                ])
            case "profile_save":
                let mode = try save(args, levels)
                payload = .object(["profile": describe(mode, levels), "settings": settings])
            case "profiles_configure":
                try configure(args)
                payload = settings
            case "profile_remove": return try remove(args)
            default: throw MCPToolError("Unknown profile tool.")
            }
            guard let text = String(data: try MCPValue.encoder.encode(payload), encoding: .utf8) else {
                throw MCPToolError("Could not encode profile settings.")
            }
            return .text(text, structured: payload)
        } catch let error as MCPToolError {
            return .failed(error)
        } catch {
            return .failed(MCPToolError("Invalid profile parameters."))
        }
    }

    typealias Args = [String: MCPValue]

    /// Хелпер не является границей доверия. Проверяем поля и типы по той же схеме, что видит агент.
    private func arguments(_ request: MCPWireRequest) throws -> Args {
        try arguments(request.arguments, toolName: request.tool)
    }

    func stage(_ patches: [MCPValue], selection: MCPValue?) throws -> [MCPValue] {
        let levels = RewriteCLI.codexEfforts()
        var ids: [UUID] = []
        for patch in patches {
            let mode = try save(arguments(patch, toolName: "profile_save"), levels)
            ids.append(mode.id)
        }
        if let selection { try configure(arguments(selection, toolName: "profiles_configure")) }
        return modes.profiles.filter { ids.contains($0.id) }.map { describe($0, levels) }
    }

    private func arguments(_ value: MCPValue, toolName: String) throws -> Args {
        guard let args = value.object,
              let tool = MCPToolCatalogue.profileTools.first(where: { $0.name == toolName }),
              let fields = tool.inputSchema.value["properties"]?.object else {
            throw MCPToolError("Expected profile tool arguments.")
        }
        for (key, value) in args {
            switch fields[key]?["type"]?.string {
            case "string" where value.string != nil, "boolean" where value.bool != nil,
                "array" where value.array?.allSatisfy({ $0.string != nil }) == true: continue
            default: throw MCPToolError("Unknown or invalid parameter: \(key).")
            }
        }
        return args
    }

    private var settings: MCPValue {
        .object(["default": .string(modes.active?.id.uuidString ?? "off"), "auto_select": .bool(modes.autoSelect)])
    }

    private func apps(_ id: UUID) -> [String] {
        modes.applications.filter { $0.value == id }.keys.sorted()
    }

    private func describe(_ mode: DictationMode, _ levels: [String: [String]]) -> MCPValue {
        .object([
            "id": .string(mode.id.uuidString), "name": .string(mode.name), "prompt": .string(mode.prompt),
            "provider": .string(mode.provider.toolName), "model": .string(mode.modelID),
            "effort": .string(mode.effort ?? "auto"),
            "effort_options": .array((["auto"] + mode.effortLevels(codex: levels)).map(MCPValue.string)),
            "shortcut": .string(ProfileShortcut.name(modes.shortcuts.bindings[.profile(mode.id)])),
            "applications": .array(apps(mode.id).map(MCPValue.string)),
            "paused": .bool(modes.isPaused(mode.id)), "ready": .bool(mode.isReady)
        ])
    }

    private func lookup(_ value: String?) throws -> DictationMode {
        guard let value, let id = UUID(uuidString: value), let mode = modes.profiles.first(where: { $0.id == id })
        else { throw MCPToolError("Unknown profile id. Call profiles_list first.") }
        return mode
    }

    private func checkActivation(_ mode: DictationMode) throws {
        guard mode.isReady else { throw MCPToolError("Complete the profile before activating it.") }
        if let failure = configurationFailure(mode.provider) { throw MCPToolError(failure.localizedDescription) }
    }

    private func configure(_ args: Args) throws {
        guard !args.isEmpty else { throw MCPToolError("Specify default or auto_select.") }
        if args["auto_select"]?.bool == true && modes.applications.isEmpty {
            throw MCPToolError("Assign an application first.")
        }
        if let value = args["default"]?.string {
            if value == "off" {
                modes.activate(nil)
            } else {
                let mode = try lookup(value)
                try checkActivation(mode)
                modes.activate(mode.id)
            }
        }
        if let enabled = args["auto_select"]?.bool { modes.autoSelect = enabled }
    }

    private func edited(_ old: DictationMode?, _ args: Args, _ levels: [String: [String]]) throws -> DictationMode {
        var mode = old ?? DictationMode(name: "", prompt: "")
        if let value = args["name"]?.string { mode.name = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let value = args["prompt"]?.string { mode.prompt = value }
        if let value = args["provider"]?.string {
            guard let provider = RewriteProvider.allCases.first(where: { $0.toolName == value }) else {
                throw MCPToolError("Unsupported profile provider.")
            }
            if mode.provider != provider {
                mode.provider = provider
                mode.model = ""
                mode.effort = nil
            }
        } else if old == nil {
            throw MCPToolError("Specify provider when creating a profile.")
        }
        if let value = args["model"]?.string { mode.model = value }
        try updateEffort(&mode, old: old, value: args["effort"]?.string, levels: levels)
        return mode
    }

    private func updateEffort(
        _ mode: inout DictationMode, old: DictationMode?, value: String?, levels: [String: [String]]
    ) throws {
        let options = mode.effortLevels(codex: levels)
        if let value {
            guard value == "auto" || options.contains(value) else {
                throw MCPToolError("Choose auto or one of: \(options.joined(separator: ", ")).")
            }
            mode.effort = value == "auto" ? nil : value
        } else if old?.modelID != mode.modelID, let effort = mode.effort, !options.contains(effort) {
            mode.effort = nil
        }
    }

    private func validate(_ mode: DictationMode) throws {
        guard !mode.name.isEmpty, !mode.name.contains(where: \.isNewline), mode.name.count <= 120,
              mode.prompt.utf8.count <= 65536, !mode.prompt.utf8.contains(0), mode.modelID.utf8.count <= 512,
              mode.isReady || (!mode.provider.usesCLI && mode.modelID.isEmpty &&
                  !mode.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        else { throw MCPToolError("Check name, prompt and model id.") }
    }

    private func applications(_ args: Args, for id: UUID) throws -> [String]? {
        guard let values = args["applications"]?.array else { return nil }
        let bundleIDs = values.compactMap(\.string)
        for bundle in bundleIDs {
            guard bundle.utf8.count <= 255,
                  bundle.range(of: #"^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$"#, options: .regularExpression) != nil
            else { throw MCPToolError("Expected application bundle IDs such as com.apple.mail.") }
            if let owner = modes.applications[bundle], owner != id, args["replace"]?.bool != true {
                throw MCPToolError("App already assigned. Use replace=true to move it.")
            }
        }
        return bundleIDs
    }

    /// Проверки идут до первой записи. Весь переход синхронный на MainActor, как и правки в окне.
    private func save(_ args: Args, _ levels: [String: [String]]) throws -> DictationMode {
        let old = try args["id"]?.string.map { try lookup($0) }
        let mode = try edited(old, args, levels)
        try validate(mode)
        let id = mode.id
        let bundles = try applications(args, for: id)
        let trigger = try ProfileShortcut.parse(args["shortcut"]?.string)
        if let trigger, modes.shortcuts.conflict(of: trigger, assigningTo: .profile(id)) != nil {
            throw MCPToolError("Shortcut already in use.")
        }
        let resume = args["resume"]?.bool == true
        let activate = args["make_default"]?.bool == true
        let assigns = trigger != nil || bundles?.isEmpty == false
        let bound = !apps(id).isEmpty || modes.shortcuts.bindings[.profile(id)] != nil
        let changed = old?.provider != mode.provider || old?.modelID != mode.modelID
        if assigns && !resume && (modes.isPaused(id) || (bound && changed)) {
            throw MCPToolError("Bindings paused. Set resume=true to enable them for this model.")
        }
        if activate || resume || assigns { try checkActivation(mode) }
        modes.save(mode)
        if resume { modes.resume(id) }
        if let bundles {
            for bundle in Set(bundles) { modes.assign(application: bundle, to: id) }
            for bundle in apps(id) where !bundles.contains(bundle) { modes.assign(application: bundle, to: nil) }
        }
        if args["shortcut"] != nil {
            modes.setShortcut(trigger, for: id)
            shortcutsChanged()
        }
        if activate { modes.activate(id) }
        return mode
    }

    private func remove(_ args: Args) throws -> MCPToolOutcome {
        let mode = try lookup(args["id"]?.string)
        guard modes.profiles.count > 1, let queue else { throw MCPToolError("Cannot remove this profile.") }
        let shortcut = modes.shortcuts.bindings[.profile(mode.id)]
        let bindings = modes.applications.filter { $0.value == mode.id }
        let result = queue.submitProfileRemoval(mode, valid: { [preferences, modes] in
            preferences.mcpEnabled && preferences.mcpProfileAccess && modes.profiles.count > 1 &&
                modes.profiles.contains(mode) && modes.shortcuts.bindings[.profile(mode.id)] == shortcut &&
                modes.applications.filter { $0.value == mode.id } == bindings
        }, remove: { [modes, shortcutsChanged] in
            modes.remove(mode.id)
            if shortcut != nil { shortcutsChanged() }
        })
        guard queue.status(of: result.id) == .pending else { throw MCPToolError(result.summary) }
        return .awaitingConfirmation(id: result.id, summary: result.summary)
    }
}

extension RewriteProvider {
    var toolName: String {
        switch self {
        case .omlx: "omlx"
        case .openRouter: "openrouter"
        case .claude: "claude"
        case .codex: "codex"
        }
    }
}

private enum ProfileShortcut {
    static let keys = KeycapLogic.untranslatedKeyNames.merging([49: "Space", 36: "Return", 53: "Escape"]) { $1 }
    static let modifiers: [(String, UInt64)] = [
        ("ctrl", 0x40000), ("alt", 0x80000), ("shift", 0x20000), ("cmd", 0x100000)
    ]

    static func parse(_ raw: String?) throws -> ShortcutTrigger? {
        guard let raw, raw != "none" else { return nil }
        var parts = raw.lowercased().components(separatedBy: "+")
        guard let key = parts.popLast(), let code = keys.first(where: { $0.value.lowercased() == key })?.key,
              !parts.isEmpty else { throw MCPToolError("Use a shortcut like ctrl+alt+1 or none.") }
        var flags: UInt64 = 0
        for part in parts {
            guard let bit = modifiers.first(where: { $0.0 == part })?.1, flags & bit == 0 else {
                throw MCPToolError("Use ctrl, alt, shift or cmd once per shortcut.")
            }
            flags |= bit
        }
        return .combination(keyCode: code, modifiers: flags)
    }

    static func name(_ trigger: ShortcutTrigger?) -> String {
        guard case .combination(let code, let flags) = trigger else { return "none" }
        let parts = modifiers.filter { flags & $0.1 != 0 }.map(\.0)
        return (parts + [keys[code] ?? "Key \(code)"]).joined(separator: "+")
    }
}
