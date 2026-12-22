import Foundation
import KekosoMCPKit

struct IntegrationSetup: Equatable {
    enum Action: String {
        case open
        case signIn = "sign_in"
        case manageKey = "manage_key"
    }

    let id = UUID()
    let provider: RewriteProvider
    let action: Action
}

@MainActor
struct MCPIntegrationTools: MCPToolHandling {
    let preferences: AppPreferences
    let connections: ProviderConnections
    let routerKey: any APIKeyStoring
    let api: (any OpenRouterAPI)?
    let open: (IntegrationSetup) -> Void

    func canHandle(tool: String) -> Bool {
        MCPToolCatalogue.integrationTools.contains { $0.name == tool }
    }

    private var denied: MCPToolOutcome {
        .denied(.disabled("Enable ‘Let agents manage integrations’ in Kekoso → MCP."))
    }

    func run(
        _ request: MCPWireRequest, progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        guard preferences.mcpIntegrationAccess else { return denied }
        guard let args = request.arguments.object else { return invalid }
        let payload: MCPValue
        if request.tool == "integrations_list", args.isEmpty {
            var rows: [MCPValue] = []
            for provider in RewriteProvider.allCases {
                guard preferences.mcpIntegrationAccess, !Task.isCancelled else { return denied }
                rows.append(await describe(provider, check: false))
            }
            payload = .object(["integrations": .array(rows)])
        } else {
            guard let provider = RewriteProvider.allCases.first(where: { $0.toolName == args["provider"]?.string })
            else { return invalid }
            switch request.tool {
            case "integration_check" where args.count == 1:
                payload = await describe(provider, check: true)
            case "integration_configure" where args.count == 2:
                return configure(provider, args)
            default: return invalid
            }
        }
        guard preferences.mcpIntegrationAccess, !Task.isCancelled else { return denied }
        return result(payload)
    }

    private func configure(_ provider: RewriteProvider, _ args: [String: MCPValue]) -> MCPToolOutcome {
        guard let setup = setupRequest(provider, action: args["action"]?.string) else { return invalid }
        if setup.action == .signIn && provider == .claude && connections.claudeKey.readState() != .absent {
            return .failed(MCPToolError("Check the Anthropic key in Integrations before switching to CLI."))
        }
        open(setup)
        return result(.object([
            "provider": .string(provider.toolName), "action": .string(setup.action.rawValue),
            "status": "requested", "next": "Complete setup in Kekoso, then run integration_check."
        ]))
    }

    private func result(_ payload: MCPValue) -> MCPToolOutcome {
        guard let data = try? MCPValue.encoder.encode(payload),
              let text = String(data: data, encoding: .utf8) else { return invalid }
        return .text(text, structured: payload)
    }

    private func setupRequest(_ provider: RewriteProvider, action: String?) -> IntegrationSetup? {
        guard let action, let choice = IntegrationSetup.Action(rawValue: action),
              choice != .signIn || provider.usesCLI, choice != .manageKey || provider != .codex else { return nil }
        return IntegrationSetup(provider: provider, action: choice)
    }

    private var invalid: MCPToolOutcome {
        .failed(MCPToolError("Invalid integration request. Use only a supported provider and action. Never send keys."))
    }

    /// Отдаём только состояния из закрытого набора. Вывод CLI, ошибки API,
    /// адрес учётной записи и содержимое Связки ключей остаются на устройстве.
    private func describe(_ provider: RewriteProvider, check: Bool) async -> MCPValue {
        let store = provider == .openRouter ? routerKey : connections.store(provider)
        let state = store?.readState() ?? .absent
        let status: String
        let method: String
        switch state {
        case .unreadable:
            status = "keychain_unavailable"
            method = "unknown"
        case .absent where provider.usesCLI:
            method = "cli"
            do {
                status = try await connections.account(provider, false) ? "signed_in" : "signed_out"
            } catch RewriteFailure.missingCLI {
                status = "cli_missing"
            } catch { status = "unavailable" }
        case .absent where provider == .openRouter:
            status = "key_required"
            method = "api_key"
        default:
            let saved = state != .absent
            method = saved ? "api_key" : "local"
            status = check ? await verify(provider, state) : (saved ? "key_saved" : "unchecked")
        }
        return .object(["provider": .string(provider.toolName), "auth": .string(method), "status": .string(status)])
    }

    private func verify(_ provider: RewriteProvider, _ state: StoredKeyState) async -> String {
        if provider == .openRouter {
            guard case .present(let key) = state, let api else { return "unavailable" }
            switch await IntegrationsViewLogic.verify(rawKey: key, api: api) {
            case .accepted: return "verified"
            case .rejected: return "key_rejected"
            default: return "unavailable"
            }
        }
        do {
            try await connections.verify(provider, draft: "")
            return "verified"
        } catch RewriteFailure.missingKey { return "key_rejected" } catch { return "unavailable" }
    }
}
