//
//  WindowMiniaturizationReporter.swift
//  Kekoso
//

import AppKit
import SwiftUI

/// Сообщает вьюхе, свёрнуто ли окно, в котором она живёт.
///
/// В SwiftUI это выразить нечем, и подмены не существует: `controlActiveState` описывает
/// активность **приложения** и ключевой статус окна, а свёрнутое окно активного приложения
/// остаётся `.active` — сворачивание жёлтой кнопкой этим сигналом не ловится вовсе (REV-22).
/// `scenePhase` на macOS про сворачивание тоже молчит.
///
/// Прослойка ставится через `.background(...)` и работает так же, как `MainWindowChrome`:
/// дотягивается до `NSWindow` в `viewDidMoveToWindow`, потому что в момент создания
/// представления окна ещё нет.
struct WindowMiniaturizationReporter: NSViewRepresentable {
    /// Зовётся при появлении в окне и на каждой смене состояния. `true` — окно свёрнуто.
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ReporterView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? ReporterView)?.onChange = onChange
    }

    private final class ReporterView: NSView {
        var onChange: ((Bool) -> Void)?

        private var observers: [NSObjectProtocol] = []

        /// Переподписка на каждое перемещение между окнами, включая уход в `nil`: наблюдение
        /// адресное (`object: window`), поэтому подписка старого окна на новом бесполезна, а
        /// висящая — это утечка.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else { return }

            // Текущее состояние сообщаем сразу: экран мог появиться в уже свёрнутом окне, и
            // тогда уведомления не будет вовсе — ждать его значит навсегда остаться с `false`.
            onChange?(window.isMiniaturized)

            let center = NotificationCenter.default
            for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                let token = center.addObserver(
                    forName: name,
                    object: window,
                    queue: .main
                ) { [weak self, weak window] _ in
                    guard let window else { return }
                    self?.onChange?(window.isMiniaturized)
                }
                observers.append(token)
            }
        }

        func stopObserving() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }

        deinit {
            stopObserving()
        }
    }
}
