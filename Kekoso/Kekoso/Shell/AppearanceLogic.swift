//
//  AppearanceLogic.swift
//  Kekoso
//

import SwiftUI

/// Резолвит настройку оформления в конкретную `ColorScheme` — намеренно без `nil`.
///
/// На macOS `nil` в `preferredColorScheme` не вызывает перерисовку окна при смене системной
/// темы (известный баг с 2023 года, воспроизводится и в 2026-м): окно застревает в теме,
/// с которой было создано. Поэтому ветку «следовать системе» нельзя транслировать в `nil`
/// во вьюхе — она обязана резолвиться в `.dark` или `.light` уже здесь, до передачи
/// в `preferredColorScheme`.
nonisolated enum AppearanceLogic {
    /// - Parameters:
    ///   - setting: настройка оформления, выбранная пользователем.
    ///   - systemIsDark: текущая системная схема (тёмная/светлая), используется только
    ///     когда `setting == .system`.
    static func scheme(for setting: AppearanceSetting, systemIsDark: Bool) -> ColorScheme {
        switch setting {
        case .dark:
            return .dark
        case .light:
            return .light
        case .system:
            return systemIsDark ? .dark : .light
        }
    }

    /// Подпись варианта в пикере оформления.
    ///
    /// `.system` подписан «Auto», а не «System»: так этот же выбор называется в System
    /// Settings → Appearance на macOS, и приложение обязано говорить словами системы,
    /// а не изобретать свои.
    static func title(for setting: AppearanceSetting) -> String {
        switch setting {
        case .system:
            return Localized.text("Auto")
        case .light:
            return Localized.text("Light")
        case .dark:
            return Localized.text("Dark")
        }
    }

    /// Какие схемы показывает миниатюра варианта в настройках.
    ///
    /// У `.system` их две: этот вариант — не третья тема, а «одна из двух, по системе», и
    /// плашка показывает обе половины. Список, а не пара опциональных полей, чтобы вьюха не
    /// решала сама, сколько половин рисовать.
    static func previewSchemes(for setting: AppearanceSetting) -> [ColorScheme] {
        switch setting {
        case .system:
            return [.light, .dark]
        case .light:
            return [.light]
        case .dark:
            return [.dark]
        }
    }

    /// Порядок вариантов в пикере — тем же порядком, что в System Settings → Appearance.
    static let ordered: [AppearanceSetting] = [.system, .light, .dark]
}
