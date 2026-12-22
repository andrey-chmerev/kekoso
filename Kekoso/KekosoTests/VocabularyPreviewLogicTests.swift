//
//  VocabularyPreviewLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты предпросмотра записи словаря (`VocabularyPreviewLogic`). Предпросмотр — то, по чему
/// человек решает, сохранять ли запись, поэтому цена ошибки здесь не косметическая: показать
/// «openai → OpenAI» там, где на самом деле ничего не заменится, значит соврать в момент
/// принятия решения.
@Suite("Предпросмотр записи словаря (VocabularyPreviewLogic)")
struct VocabularyPreviewLogicTests {
    // MARK: - Термин правит написание уже услышанного слова (R9)

    @Test("термин показывает строчное слово слева и написание пользователя справа")
    func termShowsLowercaseHeardAndUserSpelling() throws {
        let preview = try #require(VocabularyPreviewLogic.preview(word: "OpenAI"))

        #expect(preview.heard == "openai")
        #expect(preview.written == "OpenAI")
        #expect(preview.changesNothing == false)
    }

    @Test("термин из одних заглавных тоже показывает строчное слово слева")
    func uppercaseTermShowsLowercaseHeard() throws {
        let preview = try #require(VocabularyPreviewLogic.preview(word: "IBM"))

        #expect(preview.heard == "ibm")
        #expect(preview.written == "IBM")
    }

    /// Главная ловушка термина и главная причина, по которой предпросмотр вообще написан:
    /// строчный термин исправно заменяет слово само на себя, и без явного сигнала человек
    /// уходит уверенным, что настроил слово.
    @Test("строчный термин ничего не меняет и говорит об этом")
    func lowercaseTermChangesNothing() throws {
        let preview = try #require(VocabularyPreviewLogic.preview(word: "openai"))

        #expect(preview.heard == "openai")
        #expect(preview.written == "openai")
        #expect(preview.changesNothing)
    }

    // MARK: - Пара показывает искомое как есть (R3)

    @Test("пара показывает искомое слева и замену справа")
    func pairShowsWordAndReplacement() throws {
        let preview = try #require(VocabularyPreviewLogic.preview(word: "super whisper", replacement: "Superwhisper"))

        #expect(preview.heard == "super whisper")
        #expect(preview.written == "Superwhisper")
        #expect(preview.changesNothing == false)
    }

    @Test("пара с совпадающими половинами ничего не меняет")
    func pairWithIdenticalHalvesChangesNothing() throws {
        let preview = try #require(VocabularyPreviewLogic.preview(word: "Kekoso", replacement: "Kekoso"))

        #expect(preview.changesNothing)
    }

    // MARK: - Предпросмотр считается настоящим движком замен

    /// Смысл теста не в самом правиле регистра (оно проверено в `VocabularyCaseRuleTests`),
    /// а в том, что предпросмотр это правило **знает**: строчная замена подстраивается под
    /// найденный фрагмент, и упрощённая подстановка «вместо word поставить replacement»
    /// показала бы здесь другое.
    @Test("строчная замена в предпросмотре подстраивается под регистр искомого (R4)")
    func previewFollowsCaseRule() throws {
        let preview = try #require(VocabularyPreviewLogic.preview(word: "Тест", replacement: "проверка"))

        #expect(preview.written == "Проверка")
    }

    @Test("предпросмотр схлопывает пробелы, как это делает конвейер")
    func previewNormalizesWhitespace() throws {
        let preview = try #require(
            VocabularyPreviewLogic.preview(word: "  super   whisper  ", replacement: "Superwhisper")
        )

        #expect(preview.heard == "super whisper")
        #expect(preview.written == "Superwhisper")
    }

    @Test("искомое со спецсимволами регекса не ломает предпросмотр")
    func previewHandlesRegexMetacharacters() throws {
        let preview = try #require(VocabularyPreviewLogic.preview(word: "c++", replacement: "C++"))

        #expect(preview.heard == "c++")
        #expect(preview.written == "C++")
    }

    /// Замена «$100» — тот же случай, что закрыт ручной склейкой в `VocabularyLogic.apply`:
    /// подстановки шаблона не происходит, поэтому «$1» не читается как ссылка на группу.
    @Test("замена с долларом попадает в предпросмотр дословно (AC9)")
    func previewInsertsReplacementVerbatim() throws {
        let preview = try #require(VocabularyPreviewLogic.preview(word: "сто долларов", replacement: "$100"))

        #expect(preview.written == "$100")
    }

    // MARK: - Показывать нечего

    @Test("пустое искомое не даёт предпросмотра")
    func emptyWordHasNoPreview() {
        #expect(VocabularyPreviewLogic.preview(word: "") == nil)
    }

    @Test("искомое из одних пробелов не даёт предпросмотра")
    func whitespaceWordHasNoPreview() {
        #expect(VocabularyPreviewLogic.preview(word: "   ") == nil)
        #expect(VocabularyPreviewLogic.preview(word: "\u{00A0}") == nil)
    }

    @Test("пустое искомое с непустой заменой всё равно не даёт предпросмотра")
    func emptyWordWithReplacementHasNoPreview() {
        #expect(VocabularyPreviewLogic.preview(word: " ", replacement: "Superwhisper") == nil)
    }
}
