import SwiftUI

struct DictationModesMenu: View {
    @ObservedObject var modes: DictationModes

    let select: (UUID?) -> Void

    var body: some View {
        Menu("Dictation modes") {
            Picker("Dictation mode", selection: Binding(get: { modes.active?.id }, set: select)) {
                Text(modes.autoSelect ? "Original" : "Original · AI off").tag(UUID?.none)
                ForEach(modes.profiles.filter(\.isReady)) { profile in
                    Text(verbatim: "\(profile.name) · \(profile.provider.rawValue)").tag(Optional(profile.id))
                }
            }
            .pickerStyle(.inline)
            if !modes.applications.isEmpty {
                Toggle("Use app profiles", isOn: $modes.autoSelect)
            }
            if !modes.profiles.contains(where: \.isReady) {
                Text("Set up a profile in Dictation modes.")
            }
        }
    }
}

struct DictationModesView: View {
    @ObservedObject var modes: DictationModes
    var rewriter: DictationRewriter?
    var monitorShortcuts: (Bool) -> Void = { _ in }
    @State private var selected: UUID?
    @State private var confirmingDelete = false
    @State private var sample = ""

    private var profile: DictationMode? {
        modes.profiles.first { $0.id == selected } ?? modes.active ?? modes.profiles.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Dictation modes")
                    .font(.system(size: 26, weight: .bold))
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Default profile").font(.caption).foregroundStyle(KekosoTheme.textSecondary)
                        if let active = modes.active {
                            Text(verbatim: [active.name, active.provider.rawValue, active.modelID]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                                .fontWeight(.semibold).lineLimit(1)
                        } else {
                            Text(modes.autoSelect ? "Original" : "Original · AI off").fontWeight(.semibold)
                        }
                    }
                    Spacer()
                    if !modes.applications.isEmpty {
                        Toggle("Use app profiles", isOn: $modes.autoSelect).toggleStyle(.switch)
                    }
                    if modes.active != nil {
                        Button(modes.applications.isEmpty ? "Turn off AI" : "Original") { modes.activate(nil) }
                    }
                }
                .padding(16)
                .kekosoBlock(highlighted: modes.active != nil)

                if let profile {
                    selector(profile)
                    ModeEditor(mode: Binding(get: {
                        modes.profiles.first { $0.id == profile.id } ?? profile
                    }, set: modes.save), sample: $sample, rewriter: rewriter,
                    active: modes.active?.id == profile.id, modes: modes, monitorShortcuts: monitorShortcuts) {
                        modes.activate(profile.id)
                    }
                    .id(profile.id.uuidString + profile.provider.rawValue)
                }
            }
            .foregroundStyle(KekosoTheme.textPrimary)
            .padding(28)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { selected = profile?.id }
    }

    private func selector(_ profile: DictationMode) -> some View {
        HStack {
            Picker("Edit profile", selection: Binding(get: { profile.id }, set: { selected = $0 })) {
                ForEach(modes.profiles) { item in
                    Text(verbatim: item.name.isEmpty ? Localized.text("Untitled") : item.name).tag(item.id)
                }
            }
            .lineLimit(1)
            Button {
                add(nil)
            } label: {
                Label("New", systemImage: "plus")
            }
            Menu {
                Button("Duplicate") { add(profile) }
                Button("Delete profile…", role: .destructive) { confirmingDelete = true }
                    .disabled(modes.profiles.count <= 1)
            } label: {
                Label("Profile actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .fixedSize()
        }
        .confirmationDialog("Delete this profile?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) {
                modes.remove(profile.id)
                monitorShortcuts(false)
                selected = modes.active?.id ?? modes.profiles.first?.id
            }
        } message: { Text(verbatim: profile.name) }
    }

    private func add(_ source: DictationMode?) {
        let base = source?.name ?? Localized.text("New profile")
        var name = base
        var number = 2
        while modes.profiles.contains(where: { $0.name == name }) {
            name = "\(base) \(number)"
            number += 1
        }
        var copy = DictationMode(name: name, prompt: source?.prompt ?? "")
        copy.provider = source?.provider ?? .omlx
        copy.model = source?.model ?? ""
        copy.effort = source?.effort
        modes.save(copy)
        selected = copy.id
    }
}

private struct ModeEditor: View {
    @Binding var mode: DictationMode
    @Binding var sample: String
    let rewriter: DictationRewriter?
    let active: Bool
    let modes: DictationModes
    let monitorShortcuts: (Bool) -> Void
    let activate: () -> Void
    @State private var models: [String] = []
    @State private var query = ""
    @State private var choosing = false
    @State private var loading = false
    @State private var refresh: UUID?
    @State private var codexEfforts: [String: [String]] = [:]
    @State private var loadError = ""
    @State private var keySaved = false
    @State private var result = ""
    @State private var failure = ""
    @State private var test: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Text("Name")
                    TextField("Profile name", text: $mode.name).labelsHidden()
                }
                GridRow {
                    Text("Provider")
                    Picker("Provider", selection: Binding(get: { mode.provider }, set: changeProvider)) {
                        ForEach(RewriteProvider.allCases, id: \.self) { item in
                            Text(verbatim: item.rawValue).tag(item)
                        }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Model")
                    modelField
                }
                effortRow
            }
            providerDetails
            Divider()
            Text("Prompt").fontWeight(.semibold)
            TextEditor(text: $mode.prompt)
                .scrollContentBackground(.hidden)
                .frame(height: 90)
                .padding(8)
                .background(KekosoTheme.controlFill.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Prompt")
            HStack {
                Text("Changes save automatically.").font(.caption).foregroundStyle(KekosoTheme.textSecondary)
                Spacer()
                if active {
                    Label("Active", systemImage: "checkmark.circle.fill").foregroundStyle(KekosoTheme.blue)
                } else {
                    Button("Make default", action: activate)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canRun)
                }
            }
        }
        .padding(16)
        .kekosoBlock()
        .task(id: refresh) { await loadModels() }
        .onChange(of: mode) { resetTest() }
        .onChange(of: mode.model) {
            if let effort = mode.effort, !mode.effortLevels(codex: codexEfforts).contains(effort) {
                mode.effort = nil
            }
        }
        .onDisappear {
            resetTest()
            refresh = nil
            loading = false
        }

        ProfileAssignmentsView(modes: modes, id: mode.id, ready: canRun, monitorShortcuts: monitorShortcuts)

        VStack(alignment: .leading, spacing: 10) {
            Text("Try this profile").fontWeight(.semibold)
            TextField("Enter a sample phrase", text: $sample, axis: .vertical)
                .lineLimit(2...6)
                .onChange(of: sample) { resetTest() }
            if test != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { resetTest() }
                }
            } else {
                Button("Test profile", action: runTest)
                    .disabled(!canRun || sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !failure.isEmpty { Text(verbatim: failure).foregroundStyle(.red) }
            if !result.isEmpty { Text(verbatim: result).textSelection(.enabled) }
        }
        .padding(16)
        .kekosoBlock()
    }

    private var canRun: Bool {
        guard mode.isReady, rewriter != nil else { return false }
        switch mode.provider {
        case .omlx: return true
        case .openRouter: return keySaved
        case .claude, .codex: return RewriteCLI.executable(mode.provider) != nil
        }
    }

    private var modelField: some View {
        HStack {
            if mode.provider.usesCLI {
                TextField("CLI default", text: $mode.model)
            } else {
                TextField("Model ID", text: $mode.model)
            }
            Button {
                query = ""
                choosing = true
            } label: {
                Label("Choose model", systemImage: "list.bullet").labelStyle(.iconOnly)
            }
            .help("Choose model")
            .disabled(models.isEmpty)
            .popover(isPresented: $choosing) {
                VStack {
                    TextField("Search models", text: $query)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(models.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) },
                                    id: \.self) { item in
                                Button {
                                    mode.model = item
                                    choosing = false
                                } label: {
                                    Text(verbatim: item).lineLimit(1).truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(6).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }.padding().frame(width: 350, height: 280)
            }
            if loading {
                ProgressView().controlSize(.small)
            } else {
                Button { refresh = UUID() } label: {
                    if mode.provider == .omlx && models.isEmpty {
                        Text("Load models")
                    } else {
                        Label("Reload models", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }
                }
                .help("Reload models")
            }
        }
    }

    @ViewBuilder private var providerDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            if mode.provider == .omlx {
                Label("Local on this Mac · 127.0.0.1:8000", systemImage: "desktopcomputer")
            } else {
                Label("The prompt and text may leave your Mac. Audio stays local.", systemImage: "network")
            }
            if mode.provider.usesCLI && RewriteCLI.executable(mode.provider) == nil {
                Text("Install the selected CLI on this Mac.")
            }
            if !loadError.isEmpty { Text(verbatim: loadError).foregroundStyle(.red) }
            if mode.provider == .openRouter && !keySaved {
                Text("Add your OpenRouter key in Integrations.")
            }
            if mode.provider.usesCLI || mode.provider == .omlx {
                Text("Manage connections in Integrations.")
            }
        }
        .font(.callout)
        .foregroundStyle(KekosoTheme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var effortRow: some View {
        let levels = mode.effortLevels(codex: codexEfforts)
        if !levels.isEmpty {
            GridRow {
                Text("Reasoning effort")
                Picker("Reasoning effort", selection: $mode.effort) {
                    if mode.provider.usesCLI {
                        Text("CLI default").tag(String?.none)
                    } else {
                        Text("Off").tag(String?.none)
                    }
                    ForEach(levels, id: \.self) { level in
                        Text(verbatim: level).tag(Optional(level))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private func changeProvider(_ provider: RewriteProvider) {
        guard provider != mode.provider else { return }
        var updated = mode
        updated.effort = nil
        updated.provider = provider
        updated.model = provider == .openRouter ? "openrouter/free" : ""
        mode = updated
        keySaved = false
        models = []
        loading = false
        loadError = ""
        refresh = provider == .omlx ? nil : UUID()
    }

    private func loadModels() async {
        guard let rewriter else { return }
        let provider = mode.provider
        if provider == .codex { codexEfforts = RewriteCLI.codexEfforts() }
        if provider == .openRouter {
            keySaved = (try? rewriter.routerKey.read())?.isEmpty == false
        }
        if provider == .omlx {
            // Открытие окна и смена профиля сами по себе не обращаются к oMLX.
            guard refresh != nil else { return }
        }
        loading = true
        loadError = ""
        do {
            let names = try await rewriter.models(for: provider)
            guard !Task.isCancelled, provider == mode.provider else { return }
            models = names
            if provider == .omlx {
                choosing = !names.isEmpty
                if names.isEmpty { loadError = RewriteFailure.localModel.localizedDescription }
            }
        } catch {
            guard !Task.isCancelled, provider == mode.provider else { return }
            models = []
            loadError = ((error as? RewriteFailure) ?? .unavailable).localizedDescription
        }
        loading = false
    }

    private func resetTest() {
        test?.cancel()
        test = nil
        result = ""
        failure = ""
    }

    private func runTest() {
        guard let rewriter else { return }
        resetTest()
        test = Task { [mode, sample] in
            do {
                let output = try await rewriter.rewrite(sample, mode: mode)
                guard !Task.isCancelled else { return }
                result = output
            } catch {
                guard !Task.isCancelled else { return }
                failure = ((error as? RewriteFailure) ?? .unavailable).localizedDescription
            }
            test = nil
        }
    }
}
