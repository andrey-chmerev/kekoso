//
//  ModelsLibraryCardViews.swift
//  Kekoso
//

import SwiftUI

/// Части карточки модели, вынесенные из `ModelsLibraryView.swift`.
///
/// Причина ровно та же, по которой из `TranscribeView.swift` уехали список очереди и выгрузка
/// расшифровки (см. `TranscribeQueueList.swift`): со строкой выбора языка и файл, и тело
/// структуры вышли за базовый долг swiftlint. Сюда переезжают куски, у которых нет ни
/// состояния, ни решений, — только рисование.
extension ModelsLibraryView {
    /// Язык распознавания этой модели (`Auto` по умолчанию у всех моделей). Стоит в карточке,
    /// а не в общих настройках: языки у моделей разные, и одна настройка на приложение
    /// означала бы выбранный под Whisper немецкий, молча уехавший в Parakeet при переключении.
    func languageRow(_ descriptor: ModelDescriptor) -> some View {
        HStack(spacing: 8) {
            // Та же колонка и тот же стиль подписи, что у «Quality» и «Speed» выше
            // (`ModelScoreBar.labelWidth`): три строки карточки читаются одной колонкой, а не
            // тремя. `lineLimit(1)` — оттуда же: подпись, не влезшая в колонку, обязана
            // ужиматься, а не переносить хвост слова на вторую строку.
            Text(ModelsLibraryLogic.languageLabel)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(KekosoTheme.textTertiary)
                .lineLimit(1)
                .frame(width: ModelScoreBar.labelWidth, alignment: .leading)

            LanguagePickerView(
                language: selectedLanguages[descriptor.identifier],
                languages: descriptor.selectableLanguages
            ) { language in
                selectedLanguages[descriptor.identifier] = language
                setLanguage(descriptor, language)
            }

            Spacer()
        }
        .help(ModelsLibraryLogic.languageHelp)
    }

    /// Логотип вендора: картинка из каталога ресурсов, если она там есть, иначе SF Symbol
    /// (`vendor.fallbackSymbol`) — тот же приём, что и `ModelDownloadRing.vendorMark` в
    /// онбординге.
    @ViewBuilder
    func vendorLogo(_ vendor: ModelVendor) -> some View {
        Group {
            if let logo = NSImage(named: vendor.logoAssetName) {
                Image(nsImage: logo)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: vendor.fallbackSymbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(KekosoTheme.textSecondary)
            }
        }
        .frame(width: 28, height: 28)
    }
}
