//
//  ModelScoreBar.swift
//  Kekoso
//

import SwiftUI

/// Шкала карточки Models library из пяти точек (R3): закрашенные точки — измеренный балл
/// 1–5, число берётся из `ModelScoreLogic`, а не рисуется на глаз (R4). Компонент ничего не
/// знает про качество/скорость — он получает уже готовые балл и подпись и просто их рисует,
/// как `GradientProgressBar` для линии прогресса.
///
/// Модель без снятого замера (`score == 0`) не закрашивает ни одной точки и подписывается
/// `ModelScoreLogic.notMeasuredText` — «на глаз» шкалы здесь нет вовсе (R5).
struct ModelScoreBar: View {
    /// Название шкалы, например «Quality» или «Speed». `LocalizedStringKey`: подпись всегда
    /// приходит литералом из карточки модели и переводится по ключу.
    let label: LocalizedStringKey

    /// Число закрашенных точек, `0...5`. Ноль — «не измерено», а не «худший балл» (R5).
    let score: Int

    /// Числовая подпись с источником замера, например «WER 7.2% · FLEURS ru», либо
    /// `ModelScoreLogic.notMeasuredText`, если замер не снят (R5, AC8).
    let text: String

    private static let dotCount = 5
    private static let dotDiameter: CGFloat = 6

    /// Ширина колонки подписи — общая для всех строк карточки модели, включая строку языка
    /// (`ModelsLibraryView.languageRow`), которая шкалой не является, но обязана стоять с ними
    /// в одной колонке.
    ///
    /// 64, а не 44: «Language» в 44 pt не помещалось и переносило последнюю букву на вторую
    /// строку. Ширина считается по самой длинной подписи, а не по самой короткой, — иначе
    /// следующая подпись длиннее «Quality» сломается тем же способом.
    static let labelWidth: CGFloat = 64

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(KekosoTheme.textTertiary)
                .lineLimit(1)
                .frame(width: Self.labelWidth, alignment: .leading)

            HStack(spacing: 4) {
                ForEach(0..<Self.dotCount, id: \.self) { index in
                    Circle()
                        .fill(index < score ? AnyShapeStyle(KekosoTheme.accent) : AnyShapeStyle(KekosoTheme.stroke))
                        .frame(width: Self.dotDiameter, height: Self.dotDiameter)
                }
            }

            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
        }
        // Роль и значение вручную, тем же приёмом, что и `GradientProgressBar`: пять
        // закрашенных кружков сами по себе не несут VoiceOver-семантики, а числовая подпись
        // рядом читалась бы отдельным элементом без связи с тем, что она объясняет.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) score")
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        guard score > 0 else { return text }
        return "\(score) out of 5. \(text)"
    }
}

#Preview("Score bar — measured") {
    VStack(alignment: .leading, spacing: 10) {
        ModelScoreBar(label: "Quality", score: 4, text: "WER 7.2% · FLEURS ru")
        ModelScoreBar(label: "Speed", score: 5, text: "≈210× faster than real time · M4 Pro")
    }
    .padding(20)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Score bar — not measured") {
    VStack(alignment: .leading, spacing: 10) {
        ModelScoreBar(label: "Quality", score: 0, text: ModelScoreLogic.notMeasuredText)
        ModelScoreBar(label: "Speed", score: 0, text: ModelScoreLogic.notMeasuredText)
    }
    .padding(20)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
