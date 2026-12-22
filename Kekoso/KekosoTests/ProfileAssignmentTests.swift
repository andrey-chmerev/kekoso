import Foundation
import Testing
@testable import Kekoso

@MainActor
@Suite("Назначения профилей диктовки")
struct ProfileAssignmentTests {
    private let shortcut = ShortcutTrigger.combination(keyCode: 8, modifiers: 0xC0000)

    private func configured(_ defaults: UserDefaults) -> DictationModes {
        let modes = DictationModes(defaults: defaults)
        for var profile in modes.profiles.prefix(3) {
            profile.model = "test-" + profile.id.uuidString
            modes.save(profile)
        }
        modes.activate(modes.profiles[0].id)
        return modes
    }

    @Test("Приоритет сочетания, приложения и общего профиля сохраняется между запусками")
    func precedence() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let modes = configured(defaults)
        let profiles = modes.profiles
        let bundle = "example.writer"
        modes.assign(application: bundle, to: profiles[1].id)
        modes.setShortcut(shortcut, for: profiles[2].id)
        let saved = DictationModes(defaults: defaults)
        for action in [ShortcutAction.toggleRecording, .pushToTalk, .mouse] {
            #expect(saved.resolve(action: action, bundleID: bundle) == profiles[1])
            #expect(saved.resolve(action: action, bundleID: nil) == profiles[0])
            #expect(saved.resolve(action: action, bundleID: "example.other") == profiles[0])
        }
        let explicit = ShortcutAction.profile(profiles[2].id)
        #expect(saved.shortcuts.bindings[explicit] == shortcut)
        #expect(saved.resolve(action: explicit, bundleID: bundle) == profiles[2])
        #expect(saved.active == profiles[0])
        #expect(saved.resolve(action: .translateDictation, bundleID: bundle) == nil)
        #expect(saved.resolve(action: .callRecording, bundleID: bundle) == nil)
        saved.autoSelect = false
        #expect(saved.resolve(action: .toggleRecording, bundleID: bundle) == profiles[0])
        #expect(saved.resolve(action: explicit, bundleID: bundle) == profiles[2])
        #expect(!DictationModes(defaults: defaults).autoSelect)
    }

    @Test("Можно обрабатывать только выбранные приложения, перепривязать и удалить профиль")
    func appOnly() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let modes = configured(defaults)
        modes.activate(nil)
        let first = modes.profiles[0]
        let next = modes.profiles[1]
        modes.assign(application: "a", to: first.id)
        modes.assign(application: "b", to: first.id)
        modes.assign(application: "a", to: next.id)
        #expect(modes.resolve(action: .toggleRecording, bundleID: "other") == nil)
        #expect(modes.resolve(action: .toggleRecording, bundleID: "a") == next)
        #expect(modes.resolve(action: .toggleRecording, bundleID: "b") == first)
        modes.setShortcut(shortcut, for: next.id)
        modes.remove(next.id)
        let saved = DictationModes(defaults: defaults)
        #expect(saved.applications == ["b": first.id])
        #expect(saved.shortcuts.bindings[.profile(next.id)] == nil)
        saved.assign(application: "b", to: nil)
        #expect(!saved.autoSelect)
    }

    @Test("Изменение провайдера приостанавливает привязки и не отправляет текст основному провайдеру")
    func pauseOnEdit() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let modes = configured(defaults)
        var profile = modes.profiles[1]
        modes.assign(application: "a", to: profile.id)
        modes.setShortcut(shortcut, for: profile.id)
        profile.name = "Другое имя"
        modes.save(profile)
        #expect(modes.resolve(action: .toggleRecording, bundleID: "a") == profile)
        profile.provider = .openRouter
        modes.save(profile)
        let saved = DictationModes(defaults: defaults)
        #expect(saved.isPaused(profile.id))
        #expect(saved.resolve(action: .toggleRecording, bundleID: "a") == nil)
        #expect(saved.resolve(action: .profile(profile.id), bundleID: "a") == nil)
        saved.resume(profile.id)
        #expect(saved.resolve(action: .toggleRecording, bundleID: "a") == profile)
        #expect(saved.resolve(action: .profile(profile.id), bundleID: nil) == profile)
    }

    @Test("Конфликт проверяется в обе стороны, обычные буквы остаются приложениям")
    func conflicts() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let modes = configured(defaults)
        let first = modes.profiles[0].id
        let next = modes.profiles[1].id
        modes.setShortcut(.combination(keyCode: 8, modifiers: 0), for: first)
        #expect(modes.shortcuts.bindings[.profile(first)] == nil)
        modes.setShortcut(shortcut, for: first)
        modes.setShortcut(shortcut, for: next)
        #expect(modes.shortcuts.bindings[.profile(next)] == nil)
        #expect(modes.shortcuts.conflict(of: shortcut, assigningTo: .callRecording) == .profile(first))
        #expect(modes.shortcuts.conflict(of: shortcut, assigningTo: .profile(first)) == nil)
        modes.setShortcut(nil, for: first)
        var preferences = AppPreferences(defaults: defaults)
        preferences.shortcuts.bindings[.callRecording] = shortcut
        modes.setShortcut(shortcut, for: next)
        #expect(modes.shortcuts.bindings[.profile(next)] == nil)
        #expect(modes.shortcuts.bindings[.callRecording] == shortcut)
    }

    private struct Editor: DictationRewriting {
        func rewrite(_ text: String, mode: DictationMode) async throws -> String {
            mode.name + " " + text
        }
    }

    @Test("При смене правил во время записи сохраняется выбор на момент старта")
    func capturedAtStart() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let modes = configured(defaults)
        let rig = Rig()
        let chosen = modes.profiles[1]
        let explicit = modes.profiles[2]
        let app = "example.writer"
        modes.assign(application: app, to: chosen.id)
        rig.coordinator.makeRewriteSession = { action, _ in
            guard let mode = modes.resolve(action: action, bundleID: app) else { return nil }
            return RewriteSession(mode: mode, rewriter: Editor())
        }
        rig.engine.transcriptToReturn = Transcript(text: "тест")
        await rig.coordinator.beginRecording()
        modes.assign(application: app, to: modes.profiles[0].id)
        await rig.coordinator.finishRecording()
        #expect(rig.delivery.deliveredText == chosen.name + " тест")
        await rig.coordinator.beginRecording(action: .profile(explicit.id))
        await rig.coordinator.finishRecording()
        #expect(rig.delivery.deliveredText == explicit.name + " тест")
        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()
        #expect(rig.delivery.deliveredText == modes.profiles[0].name + " тест")
    }

    @Test("Сочетание запускает и останавливает только свою фразу, автоповтор игнорируется")
    func toggle() throws {
        let action = ShortcutAction.profile(UUID())
        let source = ShortcutBindings(bindings: [action: shortcut])
        let data = try JSONEncoder().encode(source)
        let restored = try JSONDecoder().decode(ShortcutBindings.self, from: data)
        let matched = try #require(ShortcutMatchLogic.match(
            bindings: restored, keyCode: 8, rawFlags: 0xC0000, isDown: true, isAutorepeat: false
        ))
        #expect(matched.action == action)
        #expect(ShortcutMatchLogic.match(
            bindings: restored, keyCode: 8, rawFlags: 0xC0000, isDown: true, isAutorepeat: true
        ) == nil)
        let monitor = EventTapHotkeyMonitor(bindings: restored)
        var starts: [ShortcutAction] = []
        var stops = 0
        monitor.onPressStart = { starts.append($0); return true }
        monitor.onPressEnd = { stops += 1 }
        monitor.perform(.key(action: matched.action, isPressed: true), at: 0)
        monitor.perform(.key(action: matched.action, isPressed: false), at: 0.1)
        monitor.perform(.key(action: .profile(UUID()), isPressed: true), at: 1)
        #expect(stops == 0)
        monitor.perform(.key(action: matched.action, isPressed: true), at: 2)
        #expect(starts == [action])
        #expect(stops == 1)
    }
}
