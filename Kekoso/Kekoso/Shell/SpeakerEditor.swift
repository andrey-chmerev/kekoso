import SwiftUI

struct SpeakerSelection: Identifiable {
    let id = UUID()
    let recording: UUID
    let number: Int
    let name: String
    let example: String
}

struct SpeakerEditor: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var name: String
    @State private var remember = false
    @State private var saving = false
    @State private var errorText: String?
    let selection: SpeakerSelection
    let save: (String, Bool) async throws -> Void

    init(selection: SpeakerSelection, save: @escaping (String, Bool) async throws -> Void) {
        self.selection = selection
        self.save = save
        _name = State(initialValue: selection.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(SpeakerLogic.label(selection.number)).font(.title2.bold())
            Text(selection.example)
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .disabled(saving)
            Toggle("Remember this voice for future calls", isOn: $remember)
                .disabled(saving)
            if let errorText {
                Text(errorText).foregroundStyle(KekosoTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("The name applies to this speaker’s turns in this call. Saved voices stay on this Mac.")
                    .foregroundStyle(.secondary).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if !selection.name.isEmpty {
                    Button("Clear name") { submit("", remember: false) }
                }
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { submit(name, remember: remember) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .disabled(saving)
        }
        .padding(24)
        .frame(width: 460)
        .background(KekosoTheme.windowBackground)
        .interactiveDismissDisabled(saving)
        .onAppear { focused = true }
    }

    private func submit(_ value: String, remember: Bool) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await save(value, remember)
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

struct SavedVoicesView: View {
    @ObservedObject var library: VoiceLibrary
    @State private var forgetting: RememberedVoice?
    @State private var errorText: String?

    var body: some View {
        if !library.profiles.isEmpty {
            DisclosureGroup {
                Divider().padding(.vertical, 6)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 224), spacing: 28)], spacing: 8) {
                    ForEach(library.profiles.sorted {
                        $0.name.localizedStandardCompare($1.name) == .orderedAscending
                    }) { voice in
                        voiceRow(voice)
                    }
                }
                if let errorText { Text(errorText).foregroundStyle(KekosoTheme.danger) }
            } label: {
                HStack(spacing: 8) {
                    Text("Saved voices").font(.headline)
                    Text(library.profiles.count, format: .number)
                        .font(.callout.weight(.medium).monospacedDigit())
                        .foregroundStyle(KekosoTheme.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(KekosoTheme.controlFill, in: Capsule())
                }
            }
            .padding(14)
            .kekosoBlock()
            .alert("Forget voice", isPresented: Binding(
                get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }
            ), presenting: forgetting) { voice in
                Button("Forget voice", role: .destructive) {
                    do {
                        try library.forget(voice.id)
                        errorText = nil
                    } catch { errorText = error.localizedDescription }
                }
                Button("Cancel", role: .cancel) {}
            } message: { voice in
                Text("Forget the voice of \(voice.name)? Past transcripts will keep the name.")
            }
        }
    }

    static func initials(_ name: String) -> String {
        String(name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)).uppercased()
    }

    private func voiceRow(_ voice: RememberedVoice) -> some View {
        HStack(spacing: 10) {
            Text(Self.initials(voice.name))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)
                .frame(width: 30, height: 30)
                .background(KekosoTheme.accent.opacity(0.22), in: Circle())
                .accessibilityHidden(true)
            Text(voice.name)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(voice.name)
            Button(role: .destructive) {
                forgetting = voice
            } label: {
                Image(systemName: "minus.circle")
                    .font(.system(size: 15))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(KekosoTheme.textSecondary)
            .help("Forget voice")
            .accessibilityLabel(Text("Forget voice") + Text(verbatim: ", " + voice.name))
        }
    }
}
