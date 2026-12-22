import AppKit
import Combine
import SwiftUI

/// После orderFront AppKit иначе опускает даже borderless-панель под строку меню.
/// Координаты здесь уже ограничены экраном в CallRecordingMascotLogic.
@MainActor
final class CallRecordingNotchPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Постоянный индикатор поверх чужих окон — осознанное отступление от обычной панели HIG:
/// запись продолжается в фоне, поэтому деактивация Kekoso не должна скрывать её состояние.
@MainActor
final class CallRecordingMascot: CallRecordingIndicatorPresenting {
    let panel: NSPanel
    let model = CallRecordingMascotModel()
    private let preferences: AppPreferences
    private var isRecording = false
    private var isPreview = false
    private var previewTask: Task<Void, Never>?
    private var finishTask: Task<Void, Never>?
    private let animatesEnding: Bool
    private var observations: Set<AnyCancellable> = []

    init(preferences: AppPreferences, animatesEnding: Bool = true) {
        self.preferences = preferences
        self.animatesEnding = animatesEnding
        self.panel = Self.makePanel()
        for name in [UserDefaults.didChangeNotification, NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &observations)
        }
    }

    static func makePanel() -> NSPanel {
        let panel = CallRecordingNotchPanel(
            contentRect: CGRect(origin: .zero, size: CallRecordingMascotLogic.panelSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        return panel
    }

    func show() {
        cancelFinishing()
        previewTask?.cancel()
        previewTask = nil
        isRecording = true
        isPreview = false
        refresh()
    }

    func hide() {
        previewTask?.cancel()
        previewTask = nil
        isRecording = false
        isPreview = false
        finish()
    }

    /// Предпросмотр не запускает захват звука и не подменяет индикатор идущей записи.
    func preview(duration: Duration = .seconds(8)) {
        guard !isRecording else { return }
        cancelFinishing()
        previewTask?.cancel()
        isPreview = true
        refresh()
        previewTask = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            self?.hide()
        }
    }

    func refresh() {
        guard isPreview || (isRecording && preferences.callRecordingMascotEnabled) else {
            if finishTask == nil { dismissImmediately() }
            return
        }
        let screens = NSScreen.screens.map { screen in
            let center = screen.auxiliaryTopLeftArea.flatMap { left in
                screen.auxiliaryTopRightArea.map { right in (left.maxX + right.minX) / 2 }
            }
            let width = screen.auxiliaryTopLeftArea.flatMap { left in
                screen.auxiliaryTopRightArea.map { right in max(0, right.minX - left.maxX) }
            }
            return CallRecordingMascotLogic.Screen(
                frame: screen.frame, visibleFrame: screen.visibleFrame,
                safeAreaTop: screen.safeAreaInsets.top, notchCenterX: center, notchWidth: width
            )
        }
        guard let index = CallRecordingMascotLogic.screenIndex(in: screens, pointer: NSEvent.mouseLocation) else {
            dismissImmediately()
            return
        }
        model.layout = CallRecordingMascotLogic.layout(on: screens[index])
        model.isPreview = isPreview
        model.character = preferences.callRecordingMascotCharacter
        panel.setFrame(model.layout.frame, display: false)
        if panel.contentView == nil {
            let content = NSHostingView(rootView: CallRecordingMascotView(model: model).appLanguage())
            // Автоматический минимальный размер NSHostingView не должен сдвигать окно из строки меню.
            content.sizingOptions = []
            panel.contentView = content
        }
        panel.setFrame(model.layout.frame, display: false)
        panel.orderFrontRegardless()
        panel.setFrame(model.layout.frame, display: false)
    }

    private func dismissImmediately() {
        finishTask?.cancel()
        finishTask = nil
        model.isFinishing = false
        panel.orderOut(nil)
        // Скрытая запись не оставляет TimelineView, который продолжал бы будить процесс.
        panel.contentView = nil
    }

    private func cancelFinishing() {
        finishTask?.cancel()
        finishTask = nil
        model.isFinishing = false
    }

    private func finish() {
        guard animatesEnding, panel.contentView != nil else {
            dismissImmediately()
            return
        }
        guard finishTask == nil else { return }
        model.isFinishing = true
        let delay: Duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .milliseconds(200) : .milliseconds(400)
        finishTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.dismissImmediately()
        }
    }
}
