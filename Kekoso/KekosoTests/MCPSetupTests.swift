import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

@MainActor
@Suite("Начать с ИИ — план, согласие и отмена")
struct MCPSetupTests {
    private var suite: String { "Kekoso.setup.\(UUID().uuidString)" }
    private func run(_ tools: MCPSetupTools, _ name: String, _ fields: [String: MCPValue] = [:],
                     client: String = "test") async -> MCPToolOutcome {
        let request = MCPWireRequest(clientInfo: .init(name: client, version: "1"), tool: name,
                                     arguments: .object(fields), requestID: "req")
        return await tools.run(request, progress: { _ in })
    }

    private func result(_ outcome: MCPToolOutcome) -> MCPValue? {
        guard case .text(_, let value) = outcome else { return nil }
        return value
    }

    @Test("Встроенная справка доступна без разрешения на изменения и не содержит данных пользователя")
    func offline() async throws {
        let suite = self.suite
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = AppPreferences(defaults: defaults)
        let modes = DictationModes(defaults: defaults)
        modes.save(DictationMode(name: "PRIVATE", prompt: "SECRET_TOKEN"))
        let tools = MCPSetupTools(profiles: .init(modes: modes, preferences: prefs, queue: nil), detection: nil)
        let guide = try #require(KekosoGuide.bundled)
        #expect(guide.recipes.count == 7)
        for topic in guide.topics.map(\.id) + ["overview", "tools", "all"] {
            let response = await run(tools, "kekoso_guide", ["topic": .string(topic)])
            let text = try #require(result(response)?["guide"]?.string)
            #expect(!text.contains("SECRET_TOKEN"))
        }
        let compact = guide.message(client: "Codex", recipe: guide.recipes.first, withGuide: false)
        #expect(compact.contains("Codex") && compact.contains(guide.recipes[0].task))
        #expect(!compact.contains(guide.markdown))
        #expect(guide.message(client: nil, recipe: nil, withGuide: true).contains(guide.markdown))
        let caps = await run(tools, "capabilities_get")
        #expect(result(caps)?["access"]?["setup"] == false)
        for name in ["setup_preview", "setup_apply", "setup_rollback",
                     "settings_get", "settings_update", "setup_diagnose"] {
            guard case .denied = await run(tools, name) else { Issue.record("Нет запрета для \(name)"); continue }
        }
    }

    @Test("Полный путь клиента от предпросмотра до отмены", arguments: ["codex", "claude-code"])
    func roundTrip(client: String) async throws {
        let suite = self.suite
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var prefs = AppPreferences(defaults: defaults)
        prefs.mcpSetupAccess = true
        let modes = DictationModes(defaults: defaults)
        let initial = modes.snapshot
        var refreshCount = 0
        let profiles = MCPProfileTools(modes: modes, preferences: prefs, queue: nil,
                                       shortcutsChanged: { refreshCount += 1 })
        let tools = MCPSetupTools(profiles: profiles, detection: nil)
        let patch: MCPValue = ["name": "Editor", "prompt": "Preserve code.",
                               "provider": .string(client == "codex" ? "codex" : "claude"),
                               "applications": ["com.apple.TextEdit"], "shortcut": "ctrl+alt+7", "make_default": true]
        let fields: [String: MCPValue] = ["settings": ["window": "mini", "sounds": "off"], "profiles": .array([patch])]
        let denied = await run(tools, "setup_preview", fields)
        #expect(result(denied) == nil)
        prefs.mcpProfileAccess = true
        let conflict = await run(tools, "setup_preview", ["profiles": .array([patch, patch])])
        #expect(result(conflict) == nil)
        let plan = await run(tools, "setup_preview", fields, client: client)
        let token = try #require(result(plan)?["plan_id"])
        #expect(modes.snapshot == initial)
        #expect(DictationModes(defaults: defaults).snapshot == initial)
        #expect(prefs.recordingWindow == .classic && refreshCount == 0)
        let args: [String: MCPValue] = ["plan_id": token, "confirmed": true]
        let foreign = await run(tools, "setup_apply", args, client: "other")
        #expect(result(foreign) == nil)
        let unapproved = await run(tools, "setup_apply", ["plan_id": token], client: client)
        #expect(result(unapproved) == nil)
        prefs.mcpProfileAccess = false
        let revoked = await run(tools, "setup_apply", args, client: client)
        #expect(result(revoked) == nil && modes.snapshot == initial)
        prefs.mcpProfileAccess = true
        let applied = await run(tools, "setup_apply", args, client: client)
        let undo = try #require(result(applied)?["rollback_id"])
        #expect(modes.active?.name == "Editor" && modes.autoSelect)
        #expect(modes.applications["com.apple.TextEdit"] == modes.active?.id)
        #expect(prefs.recordingWindow == .mini && prefs.soundEffects == .off && refreshCount == 1)
        let retry = await run(tools, "setup_apply", args, client: client)
        #expect(result(retry) == nil)
        let restored = await run(tools, "setup_rollback", ["rollback_id": undo, "confirmed": true], client: client)
        #expect(result(restored)?["restored"] == true)
        #expect(DictationModes(defaults: defaults).snapshot == initial && refreshCount == 2)
        #expect(prefs.recordingWindow == .classic && prefs.soundEffects == .simple)
    }

    @Test("Не меняем доступы и не перезаписываем ручные изменения")
    func stale() async throws {
        let suite = self.suite
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var prefs = AppPreferences(defaults: defaults)
        prefs.mcpSetupAccess = true
        let tools = MCPSetupTools(profiles: .init(modes: .init(defaults: defaults), preferences: prefs, queue: nil),
                                  detection: nil)
        for input: MCPValue in [["mcpHistoryAccess": true], ["volume": 2], ["window": "fake"], ["sounds": 0]] {
            let bad = await run(tools, "settings_update", ["settings": input, "confirmed": true])
            #expect(result(bad) == nil)
        }
        #expect(!prefs.mcpHistoryAccess)
        let plan = await run(tools, "setup_preview", ["settings": ["sounds": "off"]])
        let token = try #require(result(plan)?["plan_id"])
        prefs.soundEffects = .classic
        let expired = await run(tools, "setup_apply", ["plan_id": token, "confirmed": true])
        #expect(result(expired) == nil && prefs.soundEffects == .classic)
        let updated = await run(tools, "settings_update", ["confirmed": true, "settings": ["volume": 0]])
        let undo = try #require(result(updated)?["rollback_id"])
        prefs.soundEffectVolume = 0.9
        let staleUndo = await run(tools, "setup_rollback", ["rollback_id": undo, "confirmed": true])
        #expect(result(staleUndo) == nil && prefs.soundEffectVolume == 0.9)
    }
}
