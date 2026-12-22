import Foundation
import KekosoMCPKit

/// Черновик и одноуровневая отмена живут только в процессе приложения.
/// Идентификатор клиента — дополнительная проверка, а не замена случайному токену.
@MainActor
final class MCPSetupTools: MCPToolHandling {
    typealias Fields = [String: MCPValue]

    private struct Options: Equatable {
        var window: RecordingWindowStyle
        var sounds: SoundEffectStyle
        var volume: Double
        var speakers: Bool?

        var value: MCPValue {
            .object([
                "window": .string(window.rawValue), "sounds": .string(sounds.rawValue),
                "volume": .double(volume), "separate_speakers": speakers.map(MCPValue.bool) ?? .null
            ])
        }

        mutating func patch(_ input: MCPValue) throws {
            guard let fields = input.object, !fields.isEmpty else { throw MCPToolError("Expected settings.") }
            for (key, value) in fields {
                switch key {
                case "window" where value.string.flatMap(RecordingWindowStyle.init(rawValue:)) != nil:
                    window = value.string.flatMap(RecordingWindowStyle.init(rawValue:)) ?? window
                case "sounds" where value.string.flatMap(SoundEffectStyle.init(rawValue:)) != nil:
                    sounds = value.string.flatMap(SoundEffectStyle.init(rawValue:)) ?? sounds
                case "volume" where value.double.map({ (0...1).contains($0) }) == true:
                    volume = value.double ?? volume
                case "separate_speakers" where speakers != nil && value.bool != nil:
                    speakers = value.bool
                default: throw MCPToolError("Unsupported or unavailable setting or value.")
                }
            }
        }
    }

    private struct State: Equatable {
        var options: Options
        var modes: DictationModes.Snapshot?
    }

    private struct Change {
        let id = UUID().uuidString
        let date = Date()
        let client: MCPClientInfo
        let before: State
        let after: State
    }

    private let profiles: MCPProfileTools
    private let detection: SpeakerDetection?
    private var preferences: AppPreferences
    private var plan: Change?
    private var undo: Change?

    init(profiles: MCPProfileTools, detection: SpeakerDetection?) {
        self.profiles = profiles
        self.preferences = profiles.preferences
        self.detection = detection
    }

    func canHandle(tool: String) -> Bool { MCPToolCatalogue.setupTools.contains { $0.name == tool } }

    func run(
        _ request: MCPWireRequest, progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        let name = request.tool
        guard let args = request.arguments.object,
              let schema = MCPToolCatalogue.setupTools.first(where: { $0.name == name })?.inputSchema.value,
              let fields = schema["properties"]?.object, args.keys.allSatisfy({ fields[$0] != nil }),
              args["topic"] == nil || args["topic"]?.string != nil
        else { return .failed(MCPToolError("Invalid setup arguments.")) }
        if name != "kekoso_guide" && name != "capabilities_get" && !preferences.mcpSetupAccess {
            return .denied(.disabled("Enable ‘Let agents configure Kekoso’ in Kekoso → MCP."))
        }
        do {
            let payload = try perform(name, args, request.clientInfo)
            guard let text = String(data: try MCPValue.encoder.encode(payload), encoding: .utf8) else {
                throw MCPToolError("Unable to encode setup information.")
            }
            return .text(text, structured: payload)
        } catch let error as MCPToolError {
            return .failed(error)
        } catch {
            return .failed(MCPToolError("Unable to read setup information."))
        }
    }

    private func perform(_ name: String, _ args: Fields, _ client: MCPClientInfo) throws -> MCPValue {
        switch name {
        case "kekoso_guide":
            return try KekosoGuide.response(topic: args["topic"]?.string)
        case "capabilities_get":
            return capabilities
        case "settings_get":
            return current.options.value
        case "setup_diagnose":
            let permissions = PermissionsService().snapshot
            return .object([
                "onboarding_complete": .bool(preferences.onboardingCompleted),
                "microphone": .bool(permissions.microphone == .authorized),
                "accessibility": .bool(permissions.accessibility == .authorized),
                "paste_permission": .bool(permissions.postEvent == .authorized),
                "selected_model": preferences.activeModelIdentifier.map(MCPValue.string) ?? .null,
                "speaker_model_installed": .bool(detection?.installed == true),
                "next": "Check models_list for installed models. Change macOS permissions in System Settings."
            ])
        case "setup_preview":
            return try preview(args, client)
        case "settings_update":
            return try update(args, client)
        case "setup_apply":
            guard args["confirmed"]?.bool == true, let plan, plan.id == args["plan_id"]?.string,
                  plan.client == client, Date().timeIntervalSince(plan.date) < 600 else { throw approvalError }
            return try apply(plan)
        case "setup_rollback":
            return try rollback(args, client)
        default: throw MCPToolError("Unknown setup tool.")
        }
    }

    private func update(_ args: Fields, _ client: MCPClientInfo) throws -> MCPValue {
        guard args["confirmed"]?.bool == true, let input = args["settings"] else { throw approvalError }
        var next = current
        try next.options.patch(input)
        return try apply(Change(client: client, before: current, after: next))
    }

    private func rollback(_ args: Fields, _ client: MCPClientInfo) throws -> MCPValue {
        guard args["confirmed"]?.bool == true, let undo, undo.client == client,
              undo.id == args["rollback_id"]?.string else { throw approvalError }
        try write(undo.before, replacing: undo.after)
        self.undo = nil
        plan = nil
        return .object(["restored": true, "settings": current.options.value])
    }

    private var approvalError: MCPToolError {
        MCPToolError("Explicit approval and a current token for this client are required. Check the preview.")
    }

    private var capabilities: MCPValue {
        let tools = MCPToolCatalogue.tools(youTubeAvailable: YouTubeAvailability.isEnabled)
        return .object([
            "version": .string(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"),
            "build": .string(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"),
            "tools": .array(tools.map { .string($0.name) }),
            "access": .object([
                "setup": .bool(preferences.mcpSetupAccess), "profiles": .bool(preferences.mcpProfileAccess),
                "integrations": .bool(preferences.mcpIntegrationAccess), "history": .bool(preferences.mcpHistoryAccess),
                "speakers": .bool(preferences.mcpHistoryAccess && preferences.mcpSpeakerAccess)
            ])
        ])
    }

    private var current: State {
        State(options: Options(window: preferences.recordingWindow, sounds: preferences.soundEffects,
                               volume: preferences.soundEffectVolume, speakers: detection?.enabled))
    }

    private func preview(_ args: Fields, _ client: MCPClientInfo) throws -> MCPValue {
        var before = current
        var after = before
        if let options = args["settings"] { try after.options.patch(options) }
        var result: Fields = ["before": before.options.value, "after": after.options.value]
        if args["profiles"] != nil || args["selection"] != nil {
            guard preferences.mcpProfileAccess else { throw MCPToolError("Enable profile access in Kekoso → MCP.") }
            let patches = args["profiles"]?.array ?? []
            guard args["profiles"] == nil || (1...12).contains(patches.count),
                  try MCPValue.encoder.encode(MCPValue.object(args)).count <= 65_536
            else { throw MCPToolError("Use 1–12 profile patches and at most 64 KiB.") }
            before.modes = profiles.modes.snapshot
            let draft = profiles.modes.draft()
            let editor = MCPProfileTools(modes: draft, preferences: preferences, queue: nil,
                                         configurationFailure: profiles.configurationFailure)
            let changed = try editor.stage(patches, selection: args["selection"])
            after.modes = draft.snapshot
            result["profiles"] = .array(changed)
            result["default"] = .string(draft.active?.id.uuidString ?? "off")
            result["auto_select"] = .bool(draft.autoSelect)
            result["app_rules"] = .object(draft.applications.mapValues { .string($0.uuidString) })
            result["privacy"] = "Active cloud profiles can send dictated text to a provider. Review all bindings."
        }
        guard before != after else { throw MCPToolError("No changes to apply.") }
        let change = Change(client: client, before: before, after: after)
        plan = change
        result["plan_id"] = .string(change.id)
        result["expires_in_seconds"] = .int(600)
        return .object(result)
    }

    private func apply(_ change: Change) throws -> MCPValue {
        guard change.before != change.after else { throw MCPToolError("No changes to apply.") }
        try write(change.after, replacing: change.before)
        let saved = Change(client: change.client, before: change.before, after: change.after)
        undo = saved
        plan = nil
        return .object(["applied": true, "settings": current.options.value, "rollback_id": .string(saved.id)])
    }

    /// Проверки и запись синхронны. Не затираем изменения из окна или другого клиента.
    private func write(_ value: State, replacing old: State) throws {
        if let snapshot = old.modes {
            guard preferences.mcpProfileAccess, profiles.modes.snapshot == snapshot else {
                throw MCPToolError("Profile access or profiles changed. Preview again.")
            }
        }
        guard current.options == old.options else { throw MCPToolError("Settings changed. Preview again.") }
        let options = value.options
        if options.window != old.options.window { preferences.recordingWindow = options.window }
        if options.sounds != old.options.sounds { preferences.soundEffects = options.sounds }
        if options.volume != old.options.volume { preferences.soundEffectVolume = options.volume }
        if let speakers = options.speakers, speakers != old.options.speakers { detection?.setEnabled(speakers) }
        if let snapshot = value.modes {
            profiles.modes.restore(snapshot)
            if snapshot.shortcuts != old.modes?.shortcuts { profiles.shortcutsChanged() }
        }
    }
}
