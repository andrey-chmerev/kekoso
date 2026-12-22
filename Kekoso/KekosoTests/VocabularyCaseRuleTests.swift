//
//  VocabularyCaseRuleTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты правила регистра словаря (`VocabularyLogic.applyCase`, R4, AC2, AC3): поиск
/// регистронезависимый, поэтому решение о регистре вставки принимает именно это правило —
/// ошибка здесь искажает и вставленный текст, и историю, причём необратимо.
@Suite("Правило регистра словаря (VocabularyLogic.applyCase)")
struct VocabularyCaseRuleTests {
    // MARK: - Замена с заглавной вставляется дословно (R4, AC2)

    @Test("замена с заглавной не подстраивается под строчный фрагмент")
    func replacementWithUppercaseStaysVerbatimForLowercaseMatch() {
        #expect(VocabularyLogic.applyCase(matched: "super whisper", replacement: "Superwhisper")
                == "Superwhisper")
    }

    @Test("замена с заглавной не подстраивается под ВЕРХНИЙ фрагмент (AC2)")
    func replacementWithUppercaseStaysVerbatimForUppercaseMatch() {
        #expect(VocabularyLogic.applyCase(matched: "SUPER WHISPER", replacement: "Superwhisper")
                == "Superwhisper")
    }

    @Test("замена с заглавной внутри слова сохраняется целиком")
    func replacementWithInnerUppercaseStaysVerbatim() {
        #expect(VocabularyLogic.applyCase(matched: "ай ос", replacement: "iOS") == "iOS")
        #expect(VocabularyLogic.applyCase(matched: "АЙ ОС", replacement: "iOS") == "iOS")
    }

    // MARK: - Строчная замена адаптируется к регистру фрагмента (R4, AC3)

    @Test("строчный фрагмент оставляет замену строчной (AC3)")
    func lowercaseMatchKeepsReplacementLowercase() {
        #expect(VocabularyLogic.applyCase(matched: "тест", replacement: "проверка") == "проверка")
    }

    @Test("фрагмент с первой заглавной даёт замену с первой заглавной (AC3)")
    func capitalizedMatchCapitalizesReplacement() {
        #expect(VocabularyLogic.applyCase(matched: "Тест", replacement: "проверка") == "Проверка")
    }

    @Test("ВЕРХНИЙ фрагмент даёт ВЕРХНЮЮ замену (AC3)")
    func uppercaseMatchUppercasesReplacement() {
        #expect(VocabularyLogic.applyCase(matched: "ТЕСТ", replacement: "проверка") == "ПРОВЕРКА")
    }

    @Test("латиница обрабатывается так же, как кириллица")
    func latinMatchFollowsTheSameRule() {
        #expect(VocabularyLogic.applyCase(matched: "test", replacement: "check") == "check")
        #expect(VocabularyLogic.applyCase(matched: "Test", replacement: "check") == "Check")
        #expect(VocabularyLogic.applyCase(matched: "TEST", replacement: "check") == "CHECK")
    }

    // MARK: - Многословные фрагменты и замены

    @Test("заглавной становится только первая буква многословной замены")
    func capitalizedMatchTouchesOnlyFirstLetterOfReplacement() {
        #expect(VocabularyLogic.applyCase(matched: "Тест", replacement: "проверка связи")
                == "Проверка связи")
    }

    @Test("ВЕРХНИЙ фрагмент поднимает всю многословную замену")
    func uppercaseMatchUppercasesWholeReplacement() {
        #expect(VocabularyLogic.applyCase(matched: "ТЕСТ СВЯЗИ", replacement: "проверка связи")
                == "ПРОВЕРКА СВЯЗИ")
    }

    @Test("фрагмент Из Заглавных Слов считается капитализированным, а не ВЕРХНИМ")
    func titleCasedMatchOnlyCapitalizesReplacement() {
        #expect(VocabularyLogic.applyCase(matched: "Super Whisper", replacement: "superwhisper")
                == "Superwhisper")
    }

    @Test("фрагмент со строчной первой буквой оставляет замену строчной")
    func mixedMatchStartingLowercaseKeepsReplacementLowercase() {
        #expect(VocabularyLogic.applyCase(matched: "тЕСТ", replacement: "проверка") == "проверка")
    }

    // MARK: - Границы: одна буква, отсутствие букв, пустая замена

    @Test("фрагмент из одной заглавной буквы считается ВЕРХНИМ")
    func singleUppercaseLetterCountsAsUppercase() {
        #expect(VocabularyLogic.applyCase(matched: "Я", replacement: "ясно") == "ЯСНО")
        #expect(VocabularyLogic.applyCase(matched: "I", replacement: "input") == "INPUT")
    }

    @Test("фрагмент из одной строчной буквы оставляет замену строчной")
    func singleLowercaseLetterKeepsReplacementLowercase() {
        #expect(VocabularyLogic.applyCase(matched: "я", replacement: "ясно") == "ясно")
    }

    @Test("фрагмент без букв не считается ВЕРХНИМ")
    func matchWithoutLettersIsNotTreatedAsUppercase() {
        #expect(VocabularyLogic.applyCase(matched: "123", replacement: "число") == "число")
        #expect(VocabularyLogic.applyCase(matched: "—!?", replacement: "тире") == "тире")
    }

    @Test("пустая замена остаётся пустой при любом фрагменте")
    func emptyReplacementStaysEmpty() {
        #expect(VocabularyLogic.applyCase(matched: "ТЕСТ", replacement: "").isEmpty)
        #expect(VocabularyLogic.applyCase(matched: "Тест", replacement: "").isEmpty)
        #expect(VocabularyLogic.applyCase(matched: "", replacement: "").isEmpty)
    }

    @Test("пустой фрагмент не меняет замену")
    func emptyMatchKeepsReplacementAsIs() {
        #expect(VocabularyLogic.applyCase(matched: "", replacement: "проверка") == "проверка")
    }

    // MARK: - Известное ограничение v1 (Pitfall 16)

    @Test("известное ограничение: строчная замена в начале предложения капитализируется (Pitfall 16)")
    func knownLimitationLowercaseBrandGetsCapitalizedAtSentenceStart() {
        // Это ОГРАНИЧЕНИЕ, а не желаемое поведение. Движок капитализирует первое слово фразы,
        // и правило не отличает структурную капитализацию предложения от осознанно строчного
        // ввода — запись «опен эй ай → openai» в начале предложения даёт «Openai».
        // Решено оставить так в v1: почти все бренды содержат заглавную и идут дословно.
        // Тест фиксирует ограничение, чтобы его изменение было осознанным, а не случайным.
        #expect(VocabularyLogic.applyCase(matched: "Опен эй ай", replacement: "openai") == "Openai")
    }
}
