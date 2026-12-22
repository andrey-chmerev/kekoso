//
//  VocabularyDiskMessages.swift
//  Kekoso
//

import Foundation

/// Тексты, которыми экран словаря объясняет состояние диска.
///
/// Вынесены из вью намеренно: это не оформление, а решения о том, что человек узнает про
/// свои данные. Разные беды требуют от него разного — «файл повреждён» означает «открой
/// редактором и спаси, что можно», а «папки нет» означает «делать нечего, диктовка всё
/// равно работает». Чистый тип рядом с вью — тот же приём, что у `HistoryLogic`
/// и `VocabularyViewLogic`; заодно тексты можно проверить тестом, не поднимая SwiftUI.
nonisolated enum VocabularyDiskMessages {

    /// Разные беды — разные слова. «Файл повреждён» и «папки словаря нет» требуют от человека
    /// разного: в первом случае открыть файл редактором, во втором — ничего, кроме понимания,
    /// что диктовка продолжит работать без словаря.
    static func loadFailureMessage(for error: Error) -> String {
        switch error as? VocabularyStoreError {
        case .fileCorrupted:
            return Localized.text("""
                Kekoso couldn’t read vocabulary.json. Your file was left exactly as it is — \
                nothing was overwritten — so you can open it in a text editor and rescue what’s inside. \
                Adding, editing and importing stay off until the file can be read again.
                """)
        case .baseDirectoryUnavailable:
            return Localized.text("""
                Kekoso couldn’t open the folder your vocabulary lives in, so there’s nowhere to read \
                or save words right now. Dictation keeps working — just without your vocabulary.
                """)
        case nil:
            return Localized.text(
                "Kekoso couldn’t open your vocabulary: \(error.localizedDescription) Nothing was changed."
            )
        }
    }

    static func writeFailureMessage(for error: Error) -> String {
        Localized.text(
            "Couldn’t save your vocabulary: \(error.localizedDescription) Your words on disk are unchanged."
        )
    }

    static var writeBlocked: String {
        Localized.text("Nothing was saved: Kekoso still can’t read your vocabulary file.")
    }

    /// Текст подтверждения удаления (R14, Pitfall 15).
    ///
    /// Спрашивать обязательно и обязательно этими словами: удаление правила необратимо в самом
    /// буквальном смысле — сырой расшифровки Kekoso нигде не держит, восстанавливать «как было
    /// услышано» не из чего, а уже вставленные тексты правило назад не переписывает. Диалог
    /// «точно удалить?» без этого читается как формальность, и человек жмёт «Delete», уверенный,
    /// что всегда сможет вернуть.
    static func deletionWarning(for entry: VocabularyEntry) -> String {
        let subject = entry.isTerm
            ? Localized.text("“\(entry.word)” will no longer be spelled your way in new transcripts.")
            : Localized.text(
                "“\(entry.word)” will no longer be replaced with “\(entry.replacement)” in new transcripts."
            )
        let consequence = Localized.text("""
            Kekoso keeps no copy of the original audio or wording, so this can’t be undone, \
            and transcripts it already fixed stay as they are. You can always type the word in again.
            """)
        return subject + " " + consequence
    }
}
