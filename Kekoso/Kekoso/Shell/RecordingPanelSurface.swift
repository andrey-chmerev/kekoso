//
//  RecordingPanelSurface.swift
//  Kekoso
//

import SwiftUI

/// Подложка панели по решению `RecordingPanelLogic.panelSurface` (REV-2).
///
/// На macOS 26 полупрозрачный вариант — системное стекло: у него свои блик и край, поэтому
/// ни заливки, ни обводки поверх не рисуется — именно лишняя обводка и тень окна давали
/// тёмную кайму вокруг пилюли. На более старых системах — прежний `.regularMaterial` с
/// тонкой обводкой из токена темы. Непрозрачный вариант (Reduce Transparency) одинаков везде.
///
/// Обычное стекло (`.regular`) само подстраивается под яркость того, что за ним, и переключает
/// светлоту содержимого: над светлым чужим окном пилюля становилась белой с чёрным текстом
/// при тёмной теме приложения. Поэтому берётся неадаптивное `.clear` с тонировкой и слоем
/// затемнения под выбранную схему, а схема содержимого закрепляется явно (`colorScheme`).
struct PanelSurface: ViewModifier {
    let cornerRadius: CGFloat
    let surface: RecordingPanelLogic.PanelSurface
    /// Схема панели — из модели (`RecordingPanelModel.colorScheme`), не из окружения: окружение
    /// панели не получает `preferredColorScheme` корня и подменяется стеклом.
    let colorScheme: ColorScheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    /// Подкраска стекла под схему: тёмная — глубокая тень, светлая — лёгкая белизна.
    private var glassTint: Color {
        colorScheme == .dark ? Color.black.opacity(0.35) : Color.white.opacity(0.3)
    }

    /// Затемняющий (или высветляющий) слой под содержимым — тот «dimming layer», с которым
    /// Apple и рекомендует использовать `Glass.clear`: само по себе прозрачное стекло над
    /// светлым окном не даёт тёмной пилюле контраста.
    private var dimming: Color {
        colorScheme == .dark ? Color.black.opacity(0.45) : Color.white.opacity(0.45)
    }

    func body(content: Content) -> some View {
        switch surface {
        case .material:
            if #available(macOS 26.0, *) {
                // `.clear`, а не `.regular`: обычное стекло само подстраивает светлоту под
                // яркость фона (над светлым окном тёмная пилюля через секунду становилась
                // белой) — прозрачное не адаптируется, а светлоту задают тонировка и слой ниже.
                content
                    .colorScheme(colorScheme)
                    .background { shape.fill(dimming) }
                    .glassEffect(.clear.tint(glassTint), in: shape)
            } else {
                content
                    .colorScheme(colorScheme)
                    .background { shape.fill(.regularMaterial) }
                    .overlay { shape.strokeBorder(KekosoTheme.stroke, lineWidth: 1) }
            }
        case .opaque:
            content
                .colorScheme(colorScheme)
                .background { shape.fill(KekosoTheme.surface) }
                .overlay { shape.strokeBorder(KekosoTheme.stroke, lineWidth: 1) }
        }
    }
}
