//
//  VocabularyView+Previews.swift
//  Kekoso
//

import SwiftUI

/// Превью раздела `Vocabulary` — вынесены в отдельный файл (Task 21), потому что
/// `VocabularyView.swift` вплотную подошёл к лимиту в 500 строк после появления
/// `VocabularyEditing` (`Core/VocabularyEditor.swift`), а превью не несут поведения, которое
/// стоило бы держать рядом с самим экраном.
#Preview("Vocabulary") {
    VocabularyView(
        load: {
            VocabularyLoad(entries: [
                VocabularyEntry(word: "Kekoso", source: .manual),
                VocabularyEntry(word: "git hub", replacement: "GitHub", source: .imported),
                VocabularyEntry(word: "OpenAI", source: .imported)
            ])
        },
        save: { _ in }
    )
    .frame(width: 640, height: 640)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Vocabulary — пусто") {
    VocabularyView(load: { .empty }, save: { _ in })
        .frame(width: 640, height: 640)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}

#Preview("Vocabulary — файл не читается") {
    VocabularyView(
        load: { throw VocabularyStoreError.fileCorrupted },
        save: { _ in }
    )
    .frame(width: 640, height: 640)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Vocabulary — беды файла") {
    VocabularyView(
        load: {
            VocabularyLoad(
                entries: [VocabularyEntry(word: "Kekoso", source: .manual)],
                skippedCount: 2,
                collapsedCount: 1
            )
        },
        save: { _ in }
    )
    .frame(width: 640, height: 640)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
