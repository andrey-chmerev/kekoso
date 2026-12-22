//
//  RecordingWindowOptionView.swift
//  Kekoso
//

import SwiftUI

/// Плашка выбора вида окна записи: миниатюра того, что появится поверх чужого окна, и подпись
/// под ней.
///
/// Тот же приём, что у `AppearanceOptionView`, и по той же причине: слова «Classic / Mini /
/// None» заставляют человека вообразить три незнакомых состояния, а картинка показывает их
/// сразу. Миниатюра здесь рисует не окно приложения, а именно панель поверх чужого содержимого
/// — то, что человек и увидит, нажав хоткей.
struct RecordingWindowOptionView: View {
    let style: RecordingWindowStyle
    let isSelected: Bool
    let select: () -> Void

    /// Пропорции миниатюры взяты от `AppearanceOptionView` — обе плашки стоят в одном разделе
    /// друг под другом, и разъезжающиеся размеры читались бы как небрежность.
    private static let thumbnailSize = CGSize(width: 78, height: 50)
    private static let cornerRadius: CGFloat = 6

    var body: some View {
        Button(action: select) {
            VStack(spacing: 6) {
                thumbnail
                Text(RecordingWindowLogic.title(for: style))
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? KekosoTheme.textPrimary : KekosoTheme.textSecondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(RecordingWindowLogic.title(for: style))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var thumbnail: some View {
        preview
            .frame(width: Self.thumbnailSize.width, height: Self.thumbnailSize.height)
            .background(KekosoTheme.windowBackground)
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    // Рамка выделения — системный акцент, как у выбора оформления рядом: это
                    // тот же жест выбора, и человек узнаёт его по цвету раньше, чем читает
                    // подпись.
                    .strokeBorder(
                        isSelected ? Color.accentColor : KekosoTheme.stroke,
                        lineWidth: isSelected ? 2 : 1
                    )
            }
    }

    @ViewBuilder
    private var preview: some View {
        switch style {
        case .classic:
            panelSketch(width: 58, height: 22, bars: 9, barHeight: 10)
        case .mini:
            panelSketch(width: 34, height: 14, bars: 6, barHeight: 7)
        case .promo:
            panelSketch(width: 58, height: 14, bars: 6, barHeight: 7, branded: true)
        case .none:
            // Перечёркнутый глаз, а не пустая плашка: пустота читалась бы как «миниатюра не
            // загрузилась», а символ говорит «здесь ничего не покажут» намеренно.
            Image(systemName: "eye.slash")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(KekosoTheme.textTertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Схематичная панель: скруглённая подложка с рядом столбиков волны внутри. Столбики
    /// разной высоты — иначе ряд читается как полоса прогресса, а не как звук.
    /// `branded` — слева от волны кружок-иконка и штрих-подпись: намёк на иконку и «kekoso.app»
    /// промо-пилюли, читаемый в 58 pt ширины.
    private func panelSketch(
        width: CGFloat, height: CGFloat, bars: Int, barHeight: CGFloat, branded: Bool = false
    ) -> some View {
        HStack(spacing: 5) {
            if branded {
                Circle()
                    .fill(KekosoTheme.accent)
                    .frame(width: 7, height: 7)
                Capsule()
                    .fill(KekosoTheme.textSecondary)
                    .frame(width: 16, height: 2.5)
            }
            HStack(spacing: 2) {
                ForEach(0..<bars, id: \.self) { index in
                    Capsule()
                        .fill(KekosoTheme.accent)
                        .frame(width: 2, height: barHeight * Self.barScale(index: index, count: bars))
                }
            }
        }
        .frame(width: width, height: height)
        .background {
            RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                .fill(KekosoTheme.raised)
                .overlay {
                    RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                        .strokeBorder(KekosoTheme.stroke, lineWidth: 1)
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Огибающая волны: выше к центру, ниже к краям — та же форма, что рисует `WaveformView`
    /// по живому сигналу.
    private static func barScale(index: Int, count: Int) -> CGFloat {
        guard count > 1 else { return 1 }
        let center = Double(count - 1) / 2
        let distance = abs(Double(index) - center) / center
        return CGFloat(0.45 + 0.55 * cos(distance * .pi / 2))
    }
}

#Preview("Выбор вида окна записи") {
    HStack(alignment: .top, spacing: 14) {
        ForEach(RecordingWindowLogic.ordered, id: \.self) { style in
            RecordingWindowOptionView(style: style, isSelected: style == .mini) {}
        }
    }
    .padding(24)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Выбор вида окна записи — светлая тема") {
    HStack(alignment: .top, spacing: 14) {
        ForEach(RecordingWindowLogic.ordered, id: \.self) { style in
            RecordingWindowOptionView(style: style, isSelected: style == .classic) {}
        }
    }
    .padding(24)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.light)
}
