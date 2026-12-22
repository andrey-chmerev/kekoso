//
//  MenuBarIcon.swift
//  Kekoso
//

import AppKit
import SwiftUI

/// Отрисовка иконки строки меню — волны из логотипа продукта (R7–R9).
///
/// Готовый `NSImage`, а не `Image("MenuBarWave")` прямо во вью, по двум причинам, и обе
/// эмпирические.
///
/// **Размер.** SwiftUI в `MenuBarExtra` обрабатывает кастомный ассет иначе, чем обычный
/// `Image`: картинка приходит в строку меню в собственном размере и выглядит увеличенной.
/// Единственный надёжный путь — задать `NSImage.size` вручную, сохранив пропорции ассета.
///
/// **Цвет.** Шаблонную картинку система красит сама, под тему строки меню, и `.foregroundStyle`
/// до неё не доходит. Поэтому красный получается не стилем поверх, а другим изображением:
/// шаблон заливается цветом и у результата снимается `isTemplate` — иначе система перекрасит
/// его обратно.
///
/// **Почему цвет резолвится при каждой отрисовке.** Картинки строятся через
/// `NSImage(size:flipped:drawingHandler:)`, а не рисуются один раз в битмап: `KekosoRecordDot`
/// объявляет пять вариантов — светлый, тёмный и по высококонтрастному к каждому, — и
/// запечённый битмап застрял бы в том варианте, что действовал при первом показе. Человек,
/// переключивший тему или включивший Increase Contrast посреди работы, увидел бы прежний
/// цвет до перезапуска приложения. Обработчик же вызывается системой на каждую отрисовку, и
/// `NSColor` в нём резолвится в текущем оформлении.
///
/// **Почему у распознавания нет своего цвета.** Оно рисуется той же шаблонной волной, только
/// приглушённой по прозрачности. Строка меню — системная поверхность, и цвет на ней выбирает
/// система: подставить туда фирменный токен значило бы спорить с темой пользователя ради
/// оттенка, который всё равно виден полсекунды. Приглушение же читается в любой теме и не
/// требует ни одного цветового решения.
@MainActor
enum MenuBarIcon {
    /// Насколько приглушена волна в фазе распознавания. Достаточно, чтобы отличаться от
    /// покоя с одного взгляда, и недостаточно, чтобы иконка казалась пропавшей.
    private static let processingOpacity: CGFloat = 0.45

    /// Кэш картинок по тону. Кэшировать безопасно: сами картинки динамические — цвет внутри
    /// них резолвится в момент отрисовки, а не при создании.
    private static var cache: [MenuBarIconLogic.Tint: NSImage] = [:]

    /// Картинка для текущего состояния конвейера.
    static func image(for state: RecordingState) -> NSImage? {
        image(tint: MenuBarIconLogic.tint(for: state))
    }

    static func image(tint: MenuBarIconLogic.Tint) -> NSImage? {
        if let cached = cache[tint] {
            return cached
        }
        guard let base = NSImage(named: MenuBarIconLogic.assetName) else { return nil }

        let size = menuBarSize(of: base)
        let result: NSImage
        switch tint {
        case .template:
            result = drawn(size: size) { rect in
                base.draw(in: rect)
            }
            result.isTemplate = true
        case .processing:
            result = drawn(size: size) { rect in
                base.draw(
                    in: rect,
                    from: .zero,
                    operation: .sourceOver,
                    fraction: processingOpacity
                )
            }
            result.isTemplate = true
        case .recording:
            result = drawn(size: size) { rect in
                base.draw(in: rect)
                // Резолвится здесь, внутри обработчика: в этот момент действует оформление,
                // в котором система рисует строку меню прямо сейчас.
                NSColor(KekosoTheme.recordDot).set()
                rect.fill(using: .sourceAtop)
            }
            result.isTemplate = false
        }

        cache[tint] = result
        return result
    }

    /// Размер под строку меню: высота фиксирована, ширина сохраняет пропорции волны.
    private static func menuBarSize(of image: NSImage) -> NSSize {
        let height = MenuBarIconLogic.height
        let width = image.size.height > 0
            ? image.size.width / image.size.height * height
            : height
        return NSSize(width: width, height: height)
    }

    /// Картинка, которая рисует себя заново при каждой отрисовке.
    private static func drawn(size: NSSize, body: @escaping (NSRect) -> Void) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            body(rect)
            return true
        }
    }
}
