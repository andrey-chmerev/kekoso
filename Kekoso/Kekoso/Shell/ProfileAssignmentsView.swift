import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Назначения принадлежат конкретному UUID. У копии профиля всегда пустой набор.
struct ProfileAssignmentsView: View {
    @ObservedObject var modes: DictationModes
    let id: UUID
    let ready: Bool
    let monitorShortcuts: (Bool) -> Void
    @State private var recording: ShortcutAction?
    @State private var replacement: String?
    @State private var invalidApp = false

    private var slot: ShortcutAction { .profile(id) }
    private var paused: Bool { modes.isPaused(id) }
    private var assigned: [String] {
        modes.applications.compactMap { $0.value == id ? $0.key : nil }.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if paused {
                Button("Resume assignments") { modes.resume(id) }
                    .disabled(!ready)
            }
            ShortcutRecorderView(
                action: slot, title: "Profile shortcut",
                caption: "Press to start and stop one dictation with this profile.",
                allBindings: shortcutBinding, recordingSlot: recordingSlot, canAssign: ready && !paused
            )
            .disabled((!ready || paused) && modes.shortcuts.bindings[slot] == nil)
            Divider()
            HStack {
                Text("App profiles").fontWeight(.medium)
                Spacer()
                Menu {
                    ForEach(runningApps, id: \.self) { bundleID in
                        Button { choose(bundleID) } label: { appLabel(bundleID) }
                    }
                    Divider()
                    Button("Choose application…", action: browse)
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .fixedSize()
                .disabled(!ready || paused)
            }
            if !ready {
                Text("Finish setting up this profile first.").foregroundStyle(KekosoTheme.warning)
                    .font(.caption)
            } else if paused || (!modes.autoSelect && !assigned.isEmpty) {
                Text("Automatic selection is paused.").foregroundStyle(KekosoTheme.warning).font(.caption)
            } else {
                Text("The active app at the start of dictation overrides the default profile.")
                    .font(.caption).foregroundStyle(KekosoTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(assigned, id: \.self) { bundleID in
                HStack {
                    appLabel(bundleID).help(bundleID)
                    Spacer()
                    Button {
                        modes.assign(application: bundleID, to: nil)
                    } label: {
                        Label("Remove", systemImage: "xmark").labelStyle(.iconOnly)
                    }
                    .buttonStyle(GlassIconButtonStyle(diameter: 22))
                    .accessibilityLabel("Remove \(appName(bundleID)) from the list")
                }
            }
        }
        .padding(16)
        .kekosoBlock()
        .onDisappear {
            if recording != nil { recordingSlot.wrappedValue = nil }
        }
        .confirmationDialog("Change the app’s profile?", isPresented: Binding(
            get: { replacement != nil }, set: { if !$0 { replacement = nil } }
        ), presenting: replacement) { bundleID in
            Button("Replace") { modes.assign(application: bundleID, to: id) }
        } message: { bundleID in
            let previous = modes.profiles.first { $0.id == modes.applications[bundleID] }
            Text(verbatim: appName(bundleID) + " · " + (previous?.name ?? ""))
        }
        .alert("Choose an application with a bundle ID.", isPresented: $invalidApp) {}
    }

    private var recordingSlot: Binding<ShortcutAction?> {
        Binding(get: { recording }, set: {
            recording = $0
            monitorShortcuts($0 != nil)
        })
    }

    private var shortcutBinding: Binding<ShortcutBindings> {
        Binding(get: { modes.shortcuts }, set: { updated in
            modes.setShortcut(updated.bindings[slot], for: id)
            if recording == nil { monitorShortcuts(false) }
        })
    }

    private var runningApps: [String] {
        let identifiers = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard app.activationPolicy == .regular, let bundleID = app.bundleIdentifier,
                  !assigned.contains(bundleID) else { return nil }
            return bundleID
        }
        return Set(identifiers).sorted()
    }

    private func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path)
    }

    private func appLabel(_ bundleID: String) -> some View {
        HStack(spacing: 8) {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().frame(width: 20, height: 20).accessibilityHidden(true)
            }
            Text(verbatim: appName(bundleID)).lineLimit(1)
        }
    }

    private func choose(_ bundleID: String) {
        if let previous = modes.applications[bundleID], previous != id {
            replacement = bundleID
        } else {
            modes.assign(application: bundleID, to: id)
        }
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let bundleID = Bundle(url: url)?.bundleIdentifier else {
            invalidApp = true
            return
        }
        choose(bundleID)
    }
}
