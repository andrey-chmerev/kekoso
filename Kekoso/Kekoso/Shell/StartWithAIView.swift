import AppKit
import KekosoMCPKit
import SwiftUI

struct StartWithAIView: View {
    let openMCP: () -> Void
    var copy: (String) -> Bool = { text in
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(text, forType: .string)
    }
    var installation: (MCPClientKind) -> MCPClientCardLogic.State = { kind in
        guard let entry = MCPClientConfigLogic.makeEntry(helperPath: MCPView.defaultHelperPath) else {
            return .notInstalled
        }
        return MCPClientCardLogic.initialState(
            location: MCPClientLocator().locate(kind),
            existingCommand: MCPClientCommandReader.existingCommand(for: kind), ourEntry: entry
        )
    }

    @State private var client: MCPClientKind? = .claudeCode
    @State private var status: MCPClientCardLogic.State = .checking
    @State private var includeGuide = true
    @State private var showGuide = false
    @State private var copied: String?
    @State private var failed = false
    @AppStorage("mcpEnabled") private var enabled = false
    @AppStorage("mcpSetupAccess") private var setup = false
    private let guide = KekosoGuide.bundled

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Start with AI").font(.system(size: 26, weight: .bold))
                    Spacer()
                    Button { showGuide = true } label: { Label("Guide (English)", systemImage: "book") }
                        .disabled(guide == nil)
                }
                if let guide {
                    Text("""
                        Choose an assistant, then paste the English prompt into a new chat. \
                        It will walk you through Kekoso in your language.
                        """)
                        .foregroundStyle(KekosoTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    connection
                    promptCard(guide)
                    Text("Try a specific task").font(.headline)
                    VStack(spacing: 0) {
                        ForEach(guide.recipes) { recipe in
                            if recipe.id != guide.recipes.first?.id { Divider() }
                            recipeRow(recipe, guide)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .kekosoBlock()
                } else {
                    Text("Guide unavailable. Reinstall Kekoso.")
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showGuide) { if let guide { reader(guide) } }
        .onChange(of: client, initial: true) { _, _ in refresh() }
        .onChange(of: includeGuide) { copied = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .alert("Couldn’t copy the prompt", isPresented: $failed) { Button("OK") {} }
    }

    private func refresh() {
        copied = nil
        status = client.map(installation) ?? .notInstalled
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Assistant", selection: $client) {
                Text(verbatim: "Claude Code").tag(MCPClientKind?.some(.claudeCode))
                Text(verbatim: "Codex").tag(MCPClientKind?.some(.codex))
                Text(verbatim: "Claude Desktop").tag(MCPClientKind?.some(.claudeDesktop))
                Text("Other AI").tag(MCPClientKind?.none)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: .infinity, alignment: .leading)
            .labelsHidden()
            HStack(spacing: 10) {
                Image(systemName: "puzzlepiece.extension").foregroundStyle(KekosoTheme.violet)
                VStack(alignment: .leading, spacing: 3) {
                    if client != nil && enabled {
                        Text(verbatim: "MCP · \(MCPClientCardLogic.statusText(for: status))").fontWeight(.medium)
                    } else {
                        Text("MCP is optional").fontWeight(.medium)
                    }
                    if client != nil && enabled && status == .upToDate && setup {
                        Text("Ask the assistant to verify access before making changes.")
                            .font(.caption).foregroundStyle(KekosoTheme.textSecondary)
                    } else {
                        Text("For automatic setup, enable MCP and setup access. Otherwise follow the steps in chat.")
                            .font(.caption).foregroundStyle(KekosoTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Button("Open MCP", action: openMCP)
            }
        }
        .padding(16)
        .kekosoBlock()
    }

    private func promptCard(_ guide: KekosoGuide) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Personalized setup").font(.headline)
                Spacer()
                Button { copyPrompt(guide) } label: {
                    if copied == "start" {
                        Label("Copied", systemImage: "checkmark")
                    } else {
                        Label("Copy prompt", systemImage: "doc.on.doc")
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            Text(verbatim: guide.prompt)
                .lineLimit(2).font(.callout).foregroundStyle(KekosoTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            DisclosureGroup("Preview prompt") {
                Text(verbatim: message(guide, nil))
                    .textSelection(.enabled).font(.callout).padding(.top, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            Toggle("Include the guide for chats without web access", isOn: $includeGuide)
                .font(.callout)
            Text("No personal data is copied. Nothing is sent until you paste and send it.")
                .font(.caption).foregroundStyle(KekosoTheme.textSecondary)
        }
        .padding(16)
        .kekosoBlock()
    }

    private func message(_ guide: KekosoGuide, _ recipe: KekosoGuide.Recipe?) -> String {
        let name = client == .codex ? "Codex" : client?.displayName
        return guide.message(client: name, recipe: recipe, withGuide: includeGuide, language: Localized.language)
    }

    private func copyPrompt(_ guide: KekosoGuide, _ recipe: KekosoGuide.Recipe? = nil) {
        failed = !copy(message(guide, recipe))
        copied = failed ? nil : recipe?.id ?? "start"
    }

    private func recipeRow(_ item: KekosoGuide.Recipe, _ guide: KekosoGuide) -> some View {
        let icons = ["daily": "mic", "code": "chevron.left.forwardslash.chevron.right",
                     "translate": "globe", "calls": "phone", "voices": "person.2",
                     "terms": "character.book.closed", "local": "lock"]
        let title = Text(LocalizedStringKey(item.title))
        return HStack {
            Image(systemName: icons[item.id] ?? "text.bubble")
                .frame(width: 20).foregroundStyle(KekosoTheme.textSecondary)
            title
            Spacer()
            Button { copyPrompt(guide, item) } label: {
                Image(systemName: copied == item.id ? "checkmark" : "doc.on.doc")
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("Copy prompt") + Text(verbatim: " · ") + title)
            .help(Text(verbatim: item.task))
        }
        .padding(.vertical, 4)
    }

    private func reader(_ guide: KekosoGuide) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(verbatim: "Kekoso \(guide.version)").font(.title2.bold())
                Spacer()
                Button("Done") { showGuide = false }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(guide.topics) { topic in
                        Text(verbatim: topic.title).font(.headline)
                        Text(verbatim: topic.body)
                            .textSelection(.enabled)
                        Divider()
                    }
                }
            }
        }
        .padding(24)
        .frame(minWidth: 450, idealWidth: 560, minHeight: 340, idealHeight: 430)
    }
}
