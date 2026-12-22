//
//  VocabularyEmptyState.swift
//  Kekoso
//

import SwiftUI

/// Пустое состояние словаря: объяснение и два работающих примера.
///
/// Пустой экран человек читает как поломку, поэтому объяснение здесь было и раньше. Но
/// абзацем текста разницу между «поправить написание» и «заменить слово» донести не удаётся:
/// текст в интерфейсе не читают, а прочитав — не примеряют на себя. Поэтому объяснение
/// показывает результат в тех же двух колонках, что и список записей, а каждый пример
/// подставляется в поле ввода по нажатию: HIG про онбординг прямо просит учить действием,
/// а не слайдами.
///
/// Отдельным файлом, а не секцией `VocabularyView`: раздел уже держит ввод, список, правку,
/// импорт и три состояния диска и упирается в принятые в проекте 500 строк.
struct VocabularyEmptyState: View {
    /// Подставить пример в поле ввода. Экран сам решает, как именно, — он же владеет полем
    /// и режимом замены.
    let onTry: (VocabularyViewLogic.Example) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(VocabularyViewLogic.emptyStateTitle)
                    .font(.system(size: 13, weight: .semibold))
                Text(VocabularyViewLogic.emptyStateExplanation)
                    .font(.system(size: 12))
                    .foregroundStyle(KekosoTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .kekosoBlock()

            ForEach(VocabularyViewLogic.examples) { example in
                VocabularyExampleCard(example: example) { onTry(example) }
            }
        }
    }
}

/// Карточка одного приёма: название, строка объяснения и сам пример в колонках списка.
private struct VocabularyExampleCard: View {
    let example: VocabularyViewLogic.Example
    let onTry: () -> Void

    /// Пример считается тем же движком замен, что и всё остальное (`VocabularyPreviewLogic`).
    /// Написать «openai → OpenAI» руками было бы короче ровно до первой правки правил замены,
    /// после которой первый экран продукта начал бы обещать то, чего словарь уже не делает.
    private var preview: VocabularyPreviewLogic.Preview? {
        VocabularyPreviewLogic.preview(word: example.word, replacement: example.replacement)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(example.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(KekosoTheme.textPrimary)

                Spacer(minLength: 12)

                // «Try it», а не «Add»: нажатие не создаёт запись, а заполняет поле ввода —
                // человек видит, что именно уйдёт в словарь, и жмёт «Add» сам. Кнопка, молча
                // добавляющая слово с первого экрана, оставила бы в словаре чужой пример.
                Button("Try it") { onTry() }
                    .glassButton()
                    .accessibilityLabel("Try the example “\(example.word)”")
                    .help("Put this example into the field above")
            }

            Text(example.explanation)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let preview {
                exampleColumns(preview)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    /// Те же колонки и в том же порядке, что у списка записей и у предпросмотра. Три места
    /// показывают одну и ту же таблицу, поэтому её и не приходится объяснять словами.
    private func exampleColumns(_ preview: VocabularyPreviewLogic.Preview) -> some View {
        HStack(spacing: VocabularyRowLayout.columnSpacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Kekoso hears")
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textTertiary)
                HStack(spacing: 6) {
                    Text(preview.heard)
                        .font(.system(size: 13))
                        .foregroundStyle(KekosoTheme.textSecondary)
                    if example.replacement.isEmpty {
                        Text("any case")
                            .font(.system(size: 11))
                            .foregroundStyle(KekosoTheme.textTertiary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(KekosoTheme.textTertiary)
                .frame(width: VocabularyRowLayout.arrowWidth)

            VStack(alignment: .leading, spacing: 2) {
                Text("You get")
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textTertiary)
                Text(preview.written)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(KekosoTheme.textPrimary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

#Preview("Пустой словарь с примерами") {
    VocabularyEmptyState { _ in }
        .padding(20)
        .frame(width: 620)
        .background(KekosoTheme.windowBackground)
}
