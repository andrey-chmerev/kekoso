//
//  ModelPreparationNotice.swift
//  Kekoso
//

import SwiftUI

/// Строка ожидания, пока поднимается модель: индикатор, честный заголовок, объяснение для
/// первого раза и идущие часы.
///
/// Отдельной вью, а не методом `ModelsLibraryView`: это единственное место интерфейса, которое
/// объясняет человеку многоминутную паузу, и у него своя логика перерисовки (часы тикают раз в
/// секунду) — держать её внутри карточки значило бы перерисовывать карточку целиком.
///
/// **Зачем всё это.** Первая подготовка модели — компиляция CoreML под Neural Engine: Whisper
/// large-v3-turbo поднимался 2 мин 35 с, SenseVoiceSmall — около десяти минут (M4 Max,
/// 23.08.2026), а второй раз обе укладываются в секунду. Пока здесь висела одна строка
/// «Loading the model…», трёхминутная пауза выглядела зависшим приложением — с этого и
/// начался разбор, в котором её приняли за краш.
struct ModelPreparationNotice: View {
    /// Когда нажали «Make active» — от этого считаются часы.
    let startedAt: Date

    /// Первая ли это подготовка модели на этой машине (`AppPreferences.hasPreparedModel(_:)`).
    let isFirstPreparation: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(ModelsLibraryLogic.switchingTitle(isFirstPreparation: isFirstPreparation))
                    .font(.system(size: 12, weight: isFirstPreparation ? .semibold : .regular))
                    .foregroundStyle(KekosoTheme.color(for: .secondary))
            }

            if let explanation = ModelsLibraryLogic.switchingExplanation(
                isFirstPreparation: isFirstPreparation
            ) {
                Text(explanation)
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Часы — не украшение: CoreML не сообщает ни прогресса, ни оценки оставшегося
            // времени, и растущее число остаётся единственным доказательством, что приложение
            // работает, а не повисло. `TimelineView(.periodic)` перерисовывает только эту
            // строку, не трогая карточку.
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                Text(ModelsLibraryLogic.elapsedText(context.date.timeIntervalSince(startedAt)))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(KekosoTheme.textSecondary)
                    // Значение меняется каждую секунду — VoiceOver не должен зачитывать его
                    // потоком, поэтому у строки есть собственная подпись, а не признак
                    // «обновляется часто».
                    .accessibilityLabel("Time elapsed")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview("Первая подготовка модели") {
    VStack(alignment: .leading, spacing: 20) {
        ModelPreparationNotice(startedAt: Date().addingTimeInterval(-155), isFirstPreparation: true)
        ModelPreparationNotice(startedAt: Date().addingTimeInterval(-2), isFirstPreparation: false)
    }
    .padding(20)
    .frame(width: 520)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
