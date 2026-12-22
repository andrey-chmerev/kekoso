//
//  AppearanceOptionView.swift
//  Kekoso
//

import SwiftUI

/// Плашка выбора оформления: миниатюра окна и подпись под ней.
///
/// Сегментированный контрол здесь проигрывает превью: три слова «Auto / Light / Dark»
/// заставляют человека вспоминать, как выглядит каждая тема, а картинка показывает это
/// сразу — ровно поэтому System Settings → Appearance рисует миниатюры, а не сегменты.
/// Вариант «Auto» показан половинками светлой и тёмной темы: он не третий цвет, а
/// «одно из двух, по системе», и разрезанная пополам миниатюра говорит это без подписи.
///
/// Миниатюра красится теми же токенами `KekosoTheme`, что и настоящее окно, а нужный
/// вариант берётся через `.environment(\.colorScheme, …)`. Это именно `colorScheme`, а не
/// `preferredColorScheme`: первый действует локально на поддерево, второй поднялся бы до
/// всего окна и перекрасил бы экран настроек целиком.
struct AppearanceOptionView: View {
    let setting: AppearanceSetting
    let isSelected: Bool
    let select: () -> Void

    /// Пропорции взяты от окна приложения, а не произвольные: миниатюра должна читаться
    /// как окно с сайдбаром, иначе она превращается в цветной прямоугольник.
    private static let thumbnailSize = CGSize(width: 78, height: 50)
    private static let sidebarWidth: CGFloat = 22
    private static let cornerRadius: CGFloat = 6

    var body: some View {
        Button(action: select) {
            VStack(spacing: 6) {
                thumbnail
                Text(AppearanceLogic.title(for: setting))
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? KekosoTheme.textPrimary : KekosoTheme.textSecondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AppearanceLogic.title(for: setting))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var thumbnail: some View {
        preview
            .frame(width: Self.thumbnailSize.width, height: Self.thumbnailSize.height)
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    // Рамка выделения — системный акцент, а не фирменный фиолетовый: это
                    // тот же жест выбора, что в System Settings, и человек узнаёт его по
                    // своему цвету раньше, чем читает подпись.
                    .strokeBorder(
                        isSelected ? Color.accentColor : KekosoTheme.stroke,
                        lineWidth: isSelected ? 2 : 1
                    )
            }
    }

    /// Одна схема — цельная миниатюра; две — левая половина светлая, правая тёмная.
    @ViewBuilder
    private var preview: some View {
        let schemes = AppearanceLogic.previewSchemes(for: setting)

        if schemes.count == 1, let scheme = schemes.first {
            miniature(scheme: scheme)
        } else {
            ZStack {
                miniature(scheme: .dark)
                miniature(scheme: .light)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: Self.thumbnailSize.width / 2)
                    }
            }
        }
    }

    /// Схематичное окно: слева сайдбар со строками, справа контент с акцентной плашкой.
    private func miniature(scheme: ColorScheme) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(0..<3, id: \.self) { _ in
                    Capsule().fill(KekosoTheme.textTertiary).frame(width: 11, height: 2)
                }
            }
            .frame(width: Self.sidebarWidth, alignment: .leading)
            .padding(.leading, 5)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 9)
            .background(KekosoTheme.surface)

            VStack(alignment: .leading, spacing: 5) {
                Capsule().fill(KekosoTheme.accent).frame(width: 24, height: 5)
                Capsule().fill(KekosoTheme.textTertiary).frame(width: 32, height: 3)
                Capsule().fill(KekosoTheme.textTertiary).frame(width: 18, height: 3)
            }
            .padding(.leading, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, 9)
            .background(KekosoTheme.windowBackground)
        }
        .frame(width: Self.thumbnailSize.width, height: Self.thumbnailSize.height)
        .environment(\.colorScheme, scheme)
    }
}

#Preview("Выбор оформления") {
    HStack(alignment: .top, spacing: 14) {
        ForEach(AppearanceLogic.ordered, id: \.self) { setting in
            AppearanceOptionView(setting: setting, isSelected: setting == .system) {}
        }
    }
    .padding(24)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Выбор оформления — светлая тема") {
    HStack(alignment: .top, spacing: 14) {
        ForEach(AppearanceLogic.ordered, id: \.self) { setting in
            AppearanceOptionView(setting: setting, isSelected: setting == .light) {}
        }
    }
    .padding(24)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.light)
}
