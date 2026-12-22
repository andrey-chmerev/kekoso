//
//  MainWindowChrome.swift
//  Kekoso
//

import AppKit
import SwiftUI

/// Настройки главного окна, которые в SwiftUI выразить нечем.
///
/// Полноэкранный режим отключён намеренно: главное окно — панель управления с колонками
/// фиксированной ширины, растянутая на весь экран она превращается в поле пустоты.
/// Ширина окна фиксируется декларативно (`.frame` содержимого + `.windowResizability`),
/// а вот запрет фуллскрина и состав кнопок живут только на `NSWindow`.
enum MainWindowChrome {
    /// Приводит окно к принятому виду: без фуллскрина и без зелёной кнопки.
    static func apply(to window: NSWindow) {
        disableFullScreen(for: window)
        hideZoomButton(in: window)
    }

    /// Убирает у окна полноэкранный режим — и кнопкой, и пунктом меню Window.
    ///
    /// `.fullScreenNone` взаимоисключающ с `.fullScreenPrimary`/`.fullScreenAuxiliary`,
    /// поэтому они сначала снимаются: набор с обоими флагами AppKit трактует непредсказуемо.
    static func disableFullScreen(for window: NSWindow) {
        window.collectionBehavior.remove(.fullScreenPrimary)
        window.collectionBehavior.remove(.fullScreenAuxiliary)
        window.collectionBehavior.insert(.fullScreenNone)
    }

    /// Прячет зелёную кнопку, оставляя закрытие и сворачивание. Именно `isHidden`, а не
    /// `styleMask.remove(.resizable)`: снятие `.resizable` заодно отняло бы и тягу окна
    /// за край, а расти по высоте окно должно.
    static func hideZoomButton(in window: NSWindow) {
        window.standardWindowButton(.zoomButton)?.isHidden = true
    }
}

/// Невидимая прослойка, которая дотягивается до `NSWindow` сцены и применяет к нему
/// `MainWindowChrome`. Настройка ставится в `viewDidMoveToWindow`, а не в `makeNSView`:
/// в момент создания представления окна ещё нет.
private struct MainWindowChromeConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowProbeView() }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowProbeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            MainWindowChrome.apply(to: window)

            // Повтор следующим тиком: в момент, когда представление попадает в окно,
            // титлбар SwiftUI бывает ещё не собран — кнопки зума просто нет, и первый
            // вызов молча ничего не прячет.
            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                MainWindowChrome.apply(to: window)
            }
        }
    }
}

extension View {
    /// Применяет к окну, в котором показано это представление, настройки главного окна.
    func mainWindowChrome() -> some View {
        background(MainWindowChromeConfigurator().frame(width: 0, height: 0))
    }
}
