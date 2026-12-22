import SwiftUI

struct ProviderConnectionView: View {
    let provider: RewriteProvider
    let connections: ProviderConnections
    let setup: IntegrationSetup?
    @FocusState private var focusKey: Bool

    private enum Status {
        case idle, missing, signedOut, signedIn, verified, unreadable, failed
    }

    private enum Action { case check, login, verify }

    @State private var status: Status = .idle
    @State private var action: Action?
    @State private var operation: Task<Void, Never>?
    @State private var keySaved = false
    @State private var draft = ""
    @State private var expanded = false
    @State private var errorText: String?

    private var usesAccount: Bool { provider.usesCLI && !keySaved }
    private var busy: Bool { action != nil }
    private var hasDraft: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: provider.rawValue).font(.headline)
                    statusLine.font(.callout).foregroundStyle(KekosoTheme.textSecondary)
                }
                Spacer(minLength: 0)
                if action == .login {
                    Button("Cancel") { cancel() }
                } else if usesAccount && status != .missing && status != .unreadable {
                    if status == .signedOut || status == .failed {
                        Button {
                            start(.login)
                        } label: {
                            if provider == .codex { Text("Sign in with ChatGPT") } else { Text("Sign in") }
                        }
                        .disabled(busy)
                    }
                    Button("Check") { start(.check) }.disabled(busy)
                }
            }
            if provider == .omlx {
                keyControls
            } else if provider == .claude {
                if keySaved && RewriteCLI.executable(.claude) == nil {
                    Text("Install the selected CLI on this Mac.").foregroundStyle(KekosoTheme.danger)
                }
                DisclosureGroup("Anthropic API key", isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("An API key replaces CLI sign-in for all Claude profiles. API usage is billed separately.")
                            .foregroundStyle(KekosoTheme.textSecondary)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        keyControls
                    }.padding(.top, 6)
                }
            }
            if let errorText {
                Text(errorText).font(.callout).foregroundStyle(KekosoTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
        .onAppear { refresh() }
        .onChange(of: setup, initial: true) { _, request in
            guard let request else { return }
            if request.action == .manageKey {
                expanded = true
                focusKey = true
            } else if request.action == .signIn && usesAccount && action != .login && status != .unreadable {
                if action == .check { cancel() }
                start(.login)
            }
        }
        .onDisappear { cancel() }
    }

    @ViewBuilder private var statusLine: some View {
        if action == .login {
            Text("Continue in your browser.")
        } else if busy {
            Text("Verifying…")
        } else {
            switch status {
            case .idle:
                if provider == .omlx {
                    Text(verbatim: "127.0.0.1:8000")
                } else if keySaved {
                    Text("API key saved in Keychain")
                } else {
                    Text("CLI default")
                }
            case .signedIn:
                Label("Signed in", systemImage: "checkmark.circle.fill").foregroundStyle(KekosoTheme.success)
            case .signedOut: Text("Signed out")
            case .missing: Text("Install the selected CLI on this Mac.")
            case .verified:
                Label("Verified", systemImage: "checkmark.circle.fill").foregroundStyle(KekosoTheme.success)
            case .unreadable: Text(IntegrationsViewLogic.unreadableStoredKeyText)
            case .failed: Text("Connection failed")
            }
        }
    }

    private var keyControls: some View {
        HStack {
            if keySaved {
                if provider == .omlx { Text("API key saved in Keychain").font(.callout) }
                Button("Remove key", role: .destructive) { remove() }
                Spacer(minLength: 0)
            } else if provider == .omlx {
                SecureField("oMLX API key (optional)", text: $draft).focused($focusKey)
                    .onSubmit { start(.verify) }
            } else {
                SecureField("Anthropic API key", text: $draft).focused($focusKey)
                    .onSubmit { if hasDraft { start(.verify) } }
            }
            Button("Verify") { start(.verify) }
                .disabled(provider == .claude && !keySaved && !hasDraft)
        }
        .disabled(busy)
    }

    private func refresh() {
        errorText = nil
        status = .idle
        switch connections.store(provider)?.readState() {
        case .unreadable:
            status = .unreadable
            return
        case .present: keySaved = true
        default: keySaved = false
        }
        expanded = keySaved
        if usesAccount { start(.check) }
    }

    private func remove() {
        do {
            try connections.store(provider)?.delete()
            draft = ""
            refresh()
        } catch { errorText = IntegrationsViewLogic.removeFailedText }
    }

    private func cancel() {
        operation?.cancel()
        operation = nil
        action = nil
    }

    private func start(_ request: Action) {
        guard !busy else { return }
        action = request
        errorText = nil
        operation = Task {
            defer {
                if !Task.isCancelled {
                    action = nil
                    operation = nil
                }
            }
            do {
                if request == .verify {
                    try await connections.verify(provider, draft: draft)
                    try Task.checkCancellation()
                    keySaved = keySaved || hasDraft
                    draft = ""
                    status = .verified
                } else {
                    var connected = try await connections.account(provider, false)
                    if !connected && request == .login {
                        try Task.checkCancellation()
                        connected = try await connections.account(provider, true)
                    }
                    try Task.checkCancellation()
                    status = connected ? .signedIn : .signedOut
                }
            } catch {
                guard !Task.isCancelled else { return }
                if request == .verify {
                    if error is APIKeyStoreError {
                        errorText = IntegrationsViewLogic.attemptBannerText(.storeWriteFailed)
                    } else {
                        errorText = (error as? RewriteFailure ?? .unavailable).localizedDescription
                    }
                    if keySaved || !usesAccount { status = .failed }
                } else if error as? RewriteFailure == .missingCLI {
                    status = .missing
                } else {
                    status = request == .login ? .signedOut : .failed
                    errorText = provider == .codex ? "codex login" : "claude auth login"
                }
            }
        }
    }
}
