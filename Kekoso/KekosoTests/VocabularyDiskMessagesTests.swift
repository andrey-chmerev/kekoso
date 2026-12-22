//
//  VocabularyDiskMessagesTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

// MARK: - Помощники

/// Есть ли в строке кириллица — интерфейс приложения английский (конвенция проекта, R15).
private func containsCyrillic(_ text: String) -> Bool {
    text.unicodeScalars.contains { $0.value >= 0x0400 && $0.value <= 0x04FF }
}

/// Сказана ли в тексте мысль — хоть одной из перечисленных формулировок.
///
/// Список синонимов, а не точная фраза, намеренно: тест обязан краснеть, когда из текста
/// исчезает обещание, и молчать, когда ту же мысль переписали другими словами. Сравнение с
/// целой фразой сделало бы красной любую редактуру, а `!isEmpty` не заметил бы и вырезанного
/// обещания — ровно тот бесполезный тест, которого здесь быть не должно.
private func says(_ text: String, anyOf variants: [String]) -> Bool {
    let haystack = text.lowercased()
    return variants.contains { haystack.contains($0.lowercased()) }
}

/// Утверждение о необратимости — то единственное, ради чего диалог удаления вообще
/// показывается (Pitfall 15).
private func promisesIrreversibility(_ text: String) -> Bool {
    says(text, anyOf: ["undo", "irreversible", "permanent", "no way back", "for good"])
}

/// Запись словаря в том виде, в каком её вернуло бы хранилище.
private func entry(_ word: String, _ replacement: String = "") -> VocabularyEntry {
    VocabularyEntry(word: word, replacement: replacement, source: .manual)
}

/// Посторонняя ошибка: не `VocabularyStoreError`, а всё, что может прилететь от файловой
/// системы. Описание с меткой — чтобы отличить «текст донёс причину» от «текст её проглотил».
private struct ForeignDiskFailure: LocalizedError {
    let errorDescription: String? = "The volume “Backup” was ejected [kekoso-test-marker]."

    static var description: String { ForeignDiskFailure().localizedDescription }
}

// MARK: - Чтение словаря

/// Тексты про неудачное чтение словаря.
///
/// Проверяются тестом не из формализма: это не оформление, а единственное, из чего человек
/// узнаёт судьбу своих данных. «Файл повреждён» обязано сказать, что файл **не перезаписан**
/// и его можно спасти редактором, — иначе человек решит, что спасать нечего. «Папки нет»
/// обязано сказать, что диктовка работает дальше, — иначе он решит, что сломалось всё.
/// Ветки проверяются и на различие между собой: перепутанные местами, они прошли бы любую
/// проверку «текст непустой».
@Suite("Сообщения словаря о диске: чтение")
struct VocabularyDiskMessagesLoadTests {
    private var corrupted: String { VocabularyDiskMessages.loadFailureMessage(for: VocabularyStoreError.fileCorrupted) }
    private var noFolder: String {
        VocabularyDiskMessages.loadFailureMessage(for: VocabularyStoreError.baseDirectoryUnavailable)
    }
    private var foreign: String { VocabularyDiskMessages.loadFailureMessage(for: ForeignDiskFailure()) }

    @Test("Повреждённый файл: сказано, что файл не перезаписан")
    func corruptedPromisesFileWasNotOverwritten() {
        #expect(says(corrupted, anyOf: ["overwritten", "overwrote", "left exactly as it is", "untouched", "unchanged"]))
    }

    @Test("Повреждённый файл: сказано, что его можно открыть редактором")
    func corruptedSuggestsOpeningTheFile() {
        #expect(says(corrupted, anyOf: ["editor"]))
        #expect(says(corrupted, anyOf: ["vocabulary.json", "your file", "the file"]))
    }

    @Test("Папка недоступна: сказано, что диктовка продолжает работать")
    func missingFolderPromisesDictationKeepsWorking() {
        #expect(says(noFolder, anyOf: ["dictation"]))
        #expect(says(noFolder, anyOf: ["keeps working", "still works", "keep working", "continues", "works"]))
    }

    @Test("Посторонняя ошибка: её причина попадает в текст, а не проглатывается")
    func foreignErrorCarriesItsDescription() {
        #expect(foreign.contains(ForeignDiskFailure.description))
    }

    @Test("Посторонняя ошибка: сказано, что ничего не изменилось")
    func foreignErrorPromisesNothingChanged() {
        #expect(says(foreign, anyOf: ["nothing was changed", "nothing changed", "unchanged", "nothing has changed"]))
    }

    @Test("Три беды — три разных текста: перепутанные ветки видны")
    func allThreeBranchesDiffer() {
        #expect(corrupted != noFolder)
        #expect(corrupted != foreign)
        #expect(noFolder != foreign)
    }

    @Test("Все три текста английские")
    func allThreeAreEnglish() {
        #expect(!containsCyrillic(corrupted))
        #expect(!containsCyrillic(noFolder))
        #expect(!containsCyrillic(foreign))
    }
}

// MARK: - Запись словаря

/// Тексты про неудачную запись. Оба обязаны снимать главный страх — «я только что потерял
/// словарь»: на диске лежит то же, что лежало.
@Suite("Сообщения словаря о диске: запись")
struct VocabularyDiskMessagesWriteTests {
    private var failure: String { VocabularyDiskMessages.writeFailureMessage(for: ForeignDiskFailure()) }

    @Test("Ошибка записи: причина названа")
    func writeFailureCarriesItsDescription() {
        #expect(failure.contains(ForeignDiskFailure.description))
    }

    @Test("Ошибка записи: сказано, что слова на диске не пострадали")
    func writeFailurePromisesDiskIsUnchanged() {
        #expect(says(failure, anyOf: ["unchanged", "not changed", "left as they are", "still there", "as they were"]))
    }

    @Test("Запись заблокирована: сказано, что ничего не сохранено")
    func writeBlockedPromisesNothingWasSaved() {
        let notSaved = ["nothing was saved", "nothing saved", "wasn’t saved"]

        #expect(says(VocabularyDiskMessages.writeBlocked, anyOf: notSaved))
    }

    @Test("Запись заблокирована: названа причина — файл всё ещё не читается")
    func writeBlockedNamesTheReason() {
        #expect(says(VocabularyDiskMessages.writeBlocked, anyOf: ["read"]))
    }

    @Test("Оба текста о записи английские и различаются")
    func writeMessagesAreEnglishAndDiffer() {
        #expect(!containsCyrillic(failure))
        #expect(!containsCyrillic(VocabularyDiskMessages.writeBlocked))
        #expect(failure != VocabularyDiskMessages.writeBlocked)
    }
}

// MARK: - Подтверждение удаления (R14, Pitfall 15)

/// Подпись под «точно удалить?» — единственная страховка Pitfall 15.
///
/// Удаление правила необратимо буквально: сырой расшифровки Kekoso нигде не держит, а уже
/// вставленные тексты правило назад не переписывает. Пропади из этой фразы обещание
/// необратимости — ни один гейт не заметит, а человек нажмёт «Delete», уверенный, что
/// всегда сможет вернуть. Поэтому здесь проверяется не длина текста, а каждое обещание
/// по отдельности, и обе ветки — термин и пара — по отдельности тоже.
@Suite("Подтверждение удаления записи словаря")
struct VocabularyDiskMessagesDeletionTests {
    private let termWord = "OpenAI"
    private let pairWord = "supper wisper"
    private let pairReplacement = "Superwhisper"

    private var term: String { VocabularyDiskMessages.deletionWarning(for: entry(termWord)) }
    private var pair: String { VocabularyDiskMessages.deletionWarning(for: entry(pairWord, pairReplacement)) }

    @Test("Термин: назван сам термин")
    func termNamesTheWord() {
        #expect(term.contains(termWord))
    }

    @Test("Термин: сказано, что отменить нельзя")
    func termPromisesIrreversibility() {
        #expect(promisesIrreversibility(term))
    }

    @Test("Пара: названы оба слова — искомое и замена")
    func pairNamesBothSides() {
        #expect(pair.contains(pairWord))
        #expect(pair.contains(pairReplacement))
    }

    @Test("Пара: сказано, что отменить нельзя")
    func pairPromisesIrreversibility() {
        #expect(promisesIrreversibility(pair))
    }

    @Test("Термин и пара — разные подписи, замена в подпись термина не просачивается")
    func termAndPairDiffer() {
        let sameWordAsTerm = VocabularyDiskMessages.deletionWarning(for: entry(pairWord))
        let sameWordAsPair = VocabularyDiskMessages.deletionWarning(for: entry(pairWord, pairReplacement))

        #expect(sameWordAsTerm != sameWordAsPair)
        #expect(!sameWordAsTerm.contains(pairReplacement))
    }

    @Test("Обе подписи: сказано, что копии оригинала не осталось")
    func bothSayNoCopyIsKept() {
        let noCopy = ["no copy", "keeps no copy", "doesn’t keep", "does not keep", "isn’t stored", "not stored"]

        #expect(says(term, anyOf: noCopy))
        #expect(says(pair, anyOf: noCopy))
    }

    @Test("Обе подписи: сказано, что уже исправленные расшифровки останутся как есть")
    func bothSayPastTranscriptsStay() {
        let past = ["already", "past transcripts", "existing transcripts", "stay as they are"]

        #expect(says(term, anyOf: past))
        #expect(says(pair, anyOf: past))
    }

    @Test("Обе подписи английские")
    func bothAreEnglish() {
        #expect(!containsCyrillic(term))
        #expect(!containsCyrillic(pair))
    }
}
