import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

@MainActor
@Suite("Управление профилями через MCP")
struct MCPProfileTests {
    private let suite = UUID().uuidString

    private func call(
        _ tools: MCPProfileTools, _ name: String, _ args: [String: MCPValue] = [:]
    ) async -> MCPToolOutcome {
        let request = MCPWireRequest(clientInfo: .init(name: "test", version: "1"), tool: name,
                                     arguments: .object(args), requestID: "req")
        return await tools.run(request, progress: { _ in })
    }

    @Test("Отдельное разрешение закрывает чтение и запись, идентификаторы переживают перезапуск")
    func permissions() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var prefs = AppPreferences(defaults: defaults)
        prefs.mcpHistoryAccess = true
        let modes = DictationModes(defaults: defaults)
        let tools = MCPProfileTools(modes: modes, preferences: prefs, queue: nil)
        for tool in MCPToolCatalogue.profileTools {
            guard case .denied(.disabled) = await call(tools, tool.name) else {
                Issue.record("Нет отказа для \(tool.name)")
                continue
            }
        }
        prefs.mcpProfileAccess = true
        prefs.mcpHistoryAccess = false
        guard case .text(let text, let payload) = await call(tools, "profiles_list") else {
            Issue.record("Не получен список профилей")
            return
        }
        #expect(!text.contains("api_key"))
        let first = try #require(payload?["profiles"]?.array?.first)
        #expect(first["id"]?.string == DictationModes(defaults: defaults).profiles.first?.id.uuidString)
        #expect(first["effort"] == "auto")
    }

    @Test("Создание, выбор, смена модели и повторное включение привязок видны диктовке")
    func lifecycle() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var prefs = AppPreferences(defaults: defaults)
        prefs.mcpProfileAccess = true
        let modes = DictationModes(defaults: defaults)
        var refresh = 0
        let tools = MCPProfileTools(modes: modes, preferences: prefs, queue: nil, shortcutsChanged: { refresh += 1 })
        let created = await call(tools, "profile_save", [
            "name": "Письмо", "prompt": "Пиши кратко", "provider": "codex", "model": "demo", "effort": "high",
            "applications": ["com.apple.mail"], "shortcut": "ctrl+alt+1", "make_default": true
        ])
        guard case .text(_, let payload) = created else {
            Issue.record("Не удалось создать профиль")
            return
        }
        let profile = try #require(modes.active)
        let id = MCPValue.string(profile.id.uuidString)
        #expect(payload?["profile"]?["id"] == id)
        #expect(payload?["profile"]?["shortcut"] == "ctrl+alt+1")
        #expect(refresh == 1)
        #expect(DictationModes(defaults: defaults).active?.effort == "high")
        #expect(modes.shortcuts.bindings[.profile(profile.id)] == .combination(keyCode: 18, modifiers: 0xC0000))
        _ = await call(tools, "profile_save", ["id": id, "prompt": "На английском", "effort": "low"])
        #expect(modes.active?.effort == "low")
        #expect(modes.active?.prompt == "На английском")
        _ = await call(tools, "profile_save", ["id": id, "provider": "claude"])
        #expect(modes.active == nil)
        #expect(modes.isPaused(profile.id))
        #expect(modes.resolve(action: .profile(profile.id), bundleID: nil) == nil)
        _ = await call(tools, "profile_save", ["id": id, "resume": true])
        #expect(modes.resolve(action: .toggleRecording, bundleID: "com.apple.mail")?.provider == .claude)
        _ = await call(tools, "profiles_configure", ["default": id, "auto_select": false])
        #expect(!modes.autoSelect)
        #expect(modes.active?.id == profile.id)
        #expect(modes.active?.effort == nil)
        _ = await call(tools, "profiles_configure", ["default": "off", "auto_select": true])
        #expect(modes.active == nil)
        #expect(modes.autoSelect)
        _ = await call(tools, "profile_save", ["id": id, "shortcut": "none", "applications": []])
        #expect(modes.applications.isEmpty)
        #expect(modes.shortcuts.bindings[.profile(profile.id)] == nil)
        #expect(refresh == 2)
    }

    @Test("Ошибочные и конфликтующие параметры не меняют ни профиль, ни назначения")
    func rejected() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var prefs = AppPreferences(defaults: defaults)
        prefs.mcpProfileAccess = true
        let modes = DictationModes(defaults: defaults)
        let tools = MCPProfileTools(modes: modes, preferences: prefs, queue: nil)
        _ = await call(tools, "profile_save", [
            "name": "А", "prompt": "А", "provider": "codex",
            "shortcut": "ctrl+alt+1", "applications": ["com.apple.mail"]
        ])
        let before = modes.profiles
        let cases: [[String: MCPValue]] = [
            ["effort": "bad"], ["prompt": ""], ["provider": "invalid"], ["id": "stale"], ["model": "--help"],
            ["api_key": "test"], ["shortcut": "T"], ["shortcut": "ctrl+alt+1"], ["applications": ["com.apple.mail"]],
            ["applications": [false]], ["applications": ["bad id"]], ["make_default": "true"]
        ]
        for fields in cases {
            let args = fields.merging(["name": "Б", "prompt": "Б", "provider": "codex"]) { old, _ in old }
            guard case .failed = await call(tools, "profile_save", args) else {
                Issue.record("Ожидался отказ для \(fields)")
                continue
            }
            #expect(modes.profiles == before)
            #expect(modes.applications["com.apple.mail"] == before.last?.id)
        }
    }

    @Test("Удаление ждёт подтверждения и проверяет доступ повторно", arguments: [true, false])
    func deletion(allow: Bool) async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var prefs = AppPreferences(defaults: defaults)
        prefs.mcpProfileAccess = true
        prefs.mcpEnabled = true
        let modes = DictationModes(defaults: defaults)
        let queue = MCPConfirmationQueue(vocabulary: FakeVocabularyEditor(), modelStore: FakeModelStore())
        let tools = MCPProfileTools(modes: modes, preferences: prefs, queue: queue)
        let mode = try #require(modes.profiles.first)
        let result = await call(tools, "profile_remove", ["id": .string(mode.id.uuidString)])
        guard case .awaitingConfirmation(let id, _) = result else {
            Issue.record("Нет подтверждения")
            return
        }
        #expect(modes.profiles.contains(mode))
        prefs.mcpProfileAccess = allow
        try queue.confirm(id: id)
        #expect(modes.profiles.contains(mode) == !allow)
    }
}

@MainActor
@Suite("Интеграции через MCP")
struct MCPIntegrationTests {
    private func call(
        _ tools: MCPIntegrationTools, _ name: String, _ args: [String: MCPValue] = [:]
    ) async -> MCPToolOutcome {
        let request = MCPWireRequest(clientInfo: .init(name: "test", version: "1"), tool: name,
                                     arguments: .object(args), requestID: "req")
        return await tools.run(request, progress: { _ in })
    }

    @Test("Список требует отдельного доступа, не раскрывает ключи и не запрашивает серверы")
    func listing() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var prefs = AppPreferences(defaults: defaults)
        prefs.mcpProfileAccess = true
        let connections = ProviderConnections(
            claudeKey: MemoryAPIKeyStore(storedKey: "test-secret-1"), localKey: MemoryAPIKeyStore(),
            account: { provider, login in
                #expect(!login && provider == .codex)
                return true
            }, checkKey: { _, _ in Issue.record("Лишний сетевой вызов") }
        )
        let tools = MCPIntegrationTools(preferences: prefs, connections: connections,
                                        routerKey: MemoryAPIKeyStore(storedKey: "test-secret-2"),
                                        api: nil, open: { _ in Issue.record("Лишнее окно") })
        for item in MCPToolCatalogue.integrationTools {
            #expect(tools.canHandle(tool: item.name))
            guard case .denied(.disabled) = await call(tools, item.name) else {
                Issue.record("Нет отказа при выключенном доступе")
                continue
            }
        }
        prefs.mcpIntegrationAccess = true
        guard case .text(let text, let value) = await call(tools, "integrations_list") else {
            Issue.record("Нет списка")
            return
        }
        #expect(value?["integrations"]?.array?.count == 4)
        #expect(!text.contains("test-secret"))
        #expect(text.contains("key_saved"))
        #expect(text.contains("signed_in"))
        #expect(text.contains("unchecked"))
        prefs.mcpIntegrationAccess = false
        guard case .denied = await call(tools, "integrations_list") else {
            Issue.record("Доступ сохранился после отзыва")
            return
        }
    }

    @Test("Вход и форма ключа открываются в приложении, посторонние параметры отклоняются")
    func configure() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var prefs = AppPreferences(defaults: defaults)
        prefs.mcpIntegrationAccess = true
        var opened: [IntegrationSetup] = []
        let connections = ProviderConnections(
            claudeKey: MemoryAPIKeyStore(), localKey: MemoryAPIKeyStore(),
            account: { _, _ in false }, checkKey: { provider, key in
                #expect(provider == .omlx && key == nil)
                throw RewriteFailure.missingKey
            }
        )
        let tools = MCPIntegrationTools(preferences: prefs, connections: connections,
                                        routerKey: MemoryAPIKeyStore(), api: nil, open: { opened.append($0) })
        for args: [String: MCPValue] in [
            ["provider": "codex", "action": "manage_key"], ["provider": "openrouter", "action": "sign_in"],
            ["provider": "omlx", "action": "manage_key", "key": "secret"], ["provider": "claude"],
            ["provider": "other", "action": "open"], ["provider": "codex", "action": "logout"]
        ] {
            guard case .failed = await call(tools, "integration_configure", args) else {
                Issue.record("Приняты неверные параметры")
                continue
            }
        }
        #expect(opened.isEmpty)
        _ = await call(tools, "integration_configure", ["provider": "codex", "action": "sign_in"])
        _ = await call(tools, "integration_configure", ["provider": "openrouter", "action": "manage_key"])
        #expect(opened.map(\.provider) == [.codex, .openRouter])
        #expect(opened.map(\.action) == [.signIn, .manageKey])
        guard case .text(_, let result) = await call(tools, "integration_check", ["provider": "omlx"]) else {
            Issue.record("Нет результата проверки")
            return
        }
        #expect(result?["status"] == "key_rejected")
    }
}
