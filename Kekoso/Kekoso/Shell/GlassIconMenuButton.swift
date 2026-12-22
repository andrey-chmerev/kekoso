//
//  GlassIconMenuButton.swift
//  Kekoso
//

import AppKit
import SwiftUI

/// Пункт меню иконочной кнопки. Отдельный тип, а не SwiftUI-контент: меню строится AppKit'ом
/// (см. `GlassIconMenuButton`), и вызывающему коду проще перечислить пункты данными, чем
/// собирать `NSMenu` руками на каждом экране.
enum GlassMenuEntry: Identifiable {
    case item(title: String, systemImage: String? = nil, action: () -> Void)
    case separator

    var id: String {
        switch self {
        case .item(let title, _, _): return title
        case .separator: return "—"
        }
    }
}

/// Иконочная кнопка, открывающая меню, — внешне неотличимая от соседнего
/// `GlassIconActionButton`: та же подпись, тот же стеклянный кружок, тот же отклик.
///
/// Почему не SwiftUI `Menu`. `Menu` рисует свою подложку сам и чужой фон под подписью не
/// показывает: ни `buttonStyle(.glass)` (его `Menu` не слушает вовсе), ни навешенный
/// `glassEffect` до кнопки не доезжали — значок выгрузки оставался голым рядом со стеклянным
/// кружком удаления. Здесь обычная кнопка, поэтому вид гарантированно совпадает: и она, и
/// удаление собраны из одних и тех же `GlassIconLabel` + `glassIconSurface()`.
///
/// Само меню показывается `NSMenu.popUp` в точке нажатия — обычное поведение pull-down меню
/// на macOS.
struct GlassIconMenuButton: View {
    let systemImage: String
    let entries: [GlassMenuEntry]

    @State private var isHovered = false
    /// Держит замыкания пунктов живыми, пока открыто меню: `NSMenuItem` хранит `target` слабо,
    /// и без этой ссылки обработчик успел бы исчезнуть до выбора пункта.
    @State private var relay = GlassMenuRelay()

    var body: some View {
        Button {
            showMenu()
        } label: {
            GlassIconLabel(
                systemImage: systemImage,
                color: isHovered ? KekosoTheme.textPrimary : KekosoTheme.textSecondary
            )
            .glassIconSurface()
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    private func showMenu() {
        let menu = relay.makeMenu(from: entries)
        guard let event = NSApp.currentEvent, let view = event.window?.contentView else { return }

        let point = view.convert(event.locationInWindow, from: nil)
        menu.popUp(positioning: nil, at: point, in: view)
    }
}

/// Мост между замыканиями SwiftUI и `@objc`-действиями `NSMenuItem`: пункт меню умеет звать
/// только селектор, поэтому все обработчики складываются сюда и различаются тегом.
private final class GlassMenuRelay: NSObject {
    private var handlers: [Int: () -> Void] = [:]

    func makeMenu(from entries: [GlassMenuEntry]) -> NSMenu {
        handlers.removeAll()

        let menu = NSMenu()
        for (index, entry) in entries.enumerated() {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case .item(let title, let systemImage, let action):
                let item = NSMenuItem(title: title, action: #selector(fire(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index
                if let systemImage {
                    item.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
                }
                handlers[index] = action
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc private func fire(_ sender: NSMenuItem) {
        handlers[sender.tag]?()
    }
}
