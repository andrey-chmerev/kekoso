//
//  MainWindowChromeTests.swift
//  KekosoTests
//

import AppKit
import SwiftUI
import Testing
@testable import Kekoso

@MainActor
@Suite("Оформление главного окна (MainWindowChrome)")
struct MainWindowChromeTests {
    private func makeWindow() -> NSWindow {
        NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true
        )
    }

    // MARK: - Хром окна

    @Test("полноэкранный режим окну запрещён")
    func fullScreenIsDisabled() {
        let window = makeWindow()

        MainWindowChrome.disableFullScreen(for: window)

        #expect(window.collectionBehavior.contains(.fullScreenNone))
    }

    @Test("взаимоисключающие флаги фуллскрина сняты, даже если стояли до вызова")
    func conflictingFullScreenFlagsAreRemoved() {
        let window = makeWindow()
        window.collectionBehavior = [.fullScreenPrimary, .fullScreenAuxiliary]

        MainWindowChrome.disableFullScreen(for: window)

        #expect(!window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(!window.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(window.collectionBehavior.contains(.fullScreenNone))
    }

    @Test("зелёная кнопка спрятана, закрыть и свернуть остаются")
    func zoomButtonIsHiddenAndOthersRemain() {
        let window = makeWindow()

        MainWindowChrome.apply(to: window)

        #expect(window.standardWindowButton(.zoomButton)?.isHidden == true)
        #expect(window.standardWindowButton(.closeButton)?.isHidden == false)
        #expect(window.standardWindowButton(.miniaturizeButton)?.isHidden == false)
    }

    @Test("окно остаётся тянущимся — прячется кнопка, а не возможность менять размер")
    func windowStaysResizable() {
        let window = makeWindow()

        MainWindowChrome.apply(to: window)

        #expect(window.styleMask.contains(.resizable))
    }

    @Test("модификатор доезжает до окна, в котором показано представление")
    func modifierReachesHostingWindow() {
        let window = makeWindow()
        window.collectionBehavior = [.fullScreenPrimary]

        // Проводка через `NSViewRepresentable` — единственное место, где настройка может
        // потеряться молча: сам `disableFullScreen` при этом остаётся зелёным.
        let hosting = NSHostingView(rootView: Color.clear.mainWindowChrome())
        hosting.frame = NSRect(x: 0, y: 0, width: 900, height: 560)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        #expect(window.collectionBehavior.contains(.fullScreenNone))
        #expect(!window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(window.standardWindowButton(.zoomButton)?.isHidden == true)
    }

    @Test("прочие настройки поведения окна не затрагиваются")
    func unrelatedBehaviorIsPreserved() {
        let window = makeWindow()
        window.collectionBehavior = [.managed, .participatesInCycle]

        MainWindowChrome.disableFullScreen(for: window)

        #expect(window.collectionBehavior.contains(.managed))
        #expect(window.collectionBehavior.contains(.participatesInCycle))
    }
}
