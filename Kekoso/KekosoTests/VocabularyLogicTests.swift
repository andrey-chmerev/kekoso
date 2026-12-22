//
//  VocabularyLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты компиляции словаря и одного прохода замен (R5–R10, R30).
///
/// Через этот код проходит весь надиктованный текст, а сырая расшифровка нигде не остаётся:
/// ошибочная замена искажает и вставку, и историю — навсегда. Поэтому здесь проверяется
/// не только «сработало», но и «не сработало там, где не должно», и «не сработало дважды».
@Suite("Компиляция словаря и один проход замен (VocabularyLogic)")
struct VocabularyLogicTests {
    // MARK: - Помощники

    private func entry(_ word: String, _ replacement: String = "") -> VocabularyEntry {
        VocabularyEntry(word: word, replacement: replacement)
    }

    /// Компилирует словарь и применяет его — то есть ровно тот путь, которым пойдёт диктовка.
    private func apply(_ entries: [VocabularyEntry], to text: String) throws -> String {
        let compiled = try #require(VocabularyLogic.compile(entries))
        return VocabularyLogic.apply(compiled, to: text)
    }

    // MARK: - Базовая замена (R5, AC1)

    @Test("многословная запись заменяется целиком (AC1)")
    func multiWordEntryIsReplaced() throws {
        let result = try apply([entry("super whisper", "Superwhisper")], to: "use super whisper now")
        #expect(result == "use Superwhisper now")
    }

    @Test("запись срабатывает на каждом вхождении, а не только на первом")
    func everyOccurrenceIsReplaced() throws {
        #expect(try apply([entry("кот", "пёс")], to: "кот и кот") == "пёс и пёс")
    }

    // MARK: - Границы слова (R5, AC4, DEC-004)

    @Test("буква границей слова не является: «кот» внутри «котлета» не срабатывает (AC4)")
    func matchDoesNotFireInsideLongerWord() throws {
        #expect(try apply([entry("кот", "пёс")], to: "котлета") == "котлета")
    }

    @Test("дефис границей слова является: «по» внутри «по-русски» срабатывает (DEC-004)")
    func matchFiresAcrossHyphen() throws {
        // Зафиксировано как ожидаемое поведение, а не дефект: Unicode-lookaround считает
        // границей всё, что не буква, не диакритика и не цифра. Тест стоит здесь затем,
        // чтобы смена этого решения была осознанной, а не случайной.
        #expect(try apply([entry("по", "на")], to: "по-русски") == "на-русски")
    }

    @Test("запись из небуквенных символов находится там, где `\\b` бессилен (AC10)")
    func matchFiresOnNonWordCharacters() throws {
        // `\bC\+\+\b` на этом тексте даёт ноль совпадений — правая граница требовала бы
        // словесного символа после «+». Отсюда lookaround вместо `\b`.
        let result = try apply([entry("C++", "Си-плюс-плюс")], to: "я знаю C++ хорошо")
        #expect(result == "я знаю Си-плюс-плюс хорошо")
    }

    @Test("запись с регулярочными метасимволами не роняет компиляцию всего словаря (R29, AC10)")
    func specialCharactersDoNotBreakWholeVocabulary() throws {
        let entries = [entry("C++", "Си-плюс-плюс"), entry("(с)", "©"), entry("кот", "пёс")]
        // Соседние записи обязаны продолжать работать: одна экзотическая запись не должна
        // выводить из строя весь словарь.
        #expect(try apply(entries, to: "тут кот") == "тут пёс")
        #expect(try apply(entries, to: "(с) 2026") == "© 2026")
    }

    // MARK: - Один проход, без каскада (R7, AC5)

    @Test("результат замены не подставляется под следующую запись (AC5)")
    func replacementIsNotRescanned() throws {
        // Каскад (проход на каждую запись) дал бы «волк и волк»: «кот» стал бы «пёс»,
        // а потом этот же «пёс» — «волк».
        let entries = [entry("кот", "пёс"), entry("пёс", "волк")]
        #expect(try apply(entries, to: "кот и пёс") == "пёс и волк")
    }

    @Test("порядок записей в массиве на результат не влияет (R7)")
    func entryOrderDoesNotChangeResult() throws {
        let direct = [entry("кот", "пёс"), entry("пёс", "волк")]
        let reversed = [entry("пёс", "волк"), entry("кот", "пёс")]
        #expect(try apply(direct, to: "кот и пёс") == "пёс и волк")
        #expect(try apply(reversed, to: "кот и пёс") == "пёс и волк")
    }

    // MARK: - Длинная альтернатива побеждает короткую (R8, AC6)

    @Test("пересекающиеся записи: побеждает более длинная (AC6)")
    func longestAlternativeWins() throws {
        // Короткая запись стоит в массиве ПЕРВОЙ намеренно: ICU выбирает альтернативу
        // leftmost-first, поэтому без сортировки по убыванию длины паттерн нашёл бы «super»
        // и выдал «X whisper». Тест обязан падать, если сортировку убрать.
        let entries = [entry("super", "X"), entry("super whisper", "Y")]
        #expect(try apply(entries, to: "super whisper") == "Y")
    }

    @Test("короткая запись продолжает работать сама по себе (AC6)")
    func shorterAlternativeStillMatchesAlone() throws {
        let entries = [entry("super", "X"), entry("super whisper", "Y")]
        #expect(try apply(entries, to: "super") == "X")
    }

    // MARK: - Термин: запись без замены (R9, AC7, AC8)

    @Test("термин правит написание уже распознанного слова (AC7, R9)")
    func termFixesSpelling() throws {
        #expect(try apply([entry("OpenAI")], to: "openai выпустила модель") == "OpenAI выпустила модель")
    }

    @Test("термин не угадывает транслитерацию (AC8)")
    func termDoesNotMatchTransliteration() throws {
        #expect(try apply([entry("OpenAI")], to: "опен эй ай выпустила модель") == "опен эй ай выпустила модель")
    }

    // MARK: - Замена вставляется дословно (R6, AC9)

    @Test("замена с «$1» вставляется как есть, а не как ссылка на группу (AC9)")
    func replacementWithDollarIsInsertedVerbatim() throws {
        // Подстановка через шаблон `NSRegularExpression` прочитала бы «$1» как первую группу
        // и выдала «00». Ручная склейка результата закрывает это конструктивно.
        #expect(try apply([entry("цена", "$100")], to: "цена") == "$100")
    }

    @Test("замена с обратным слэшем вставляется как есть (R6)")
    func replacementWithBackslashIsInsertedVerbatim() throws {
        #expect(try apply([entry("путь", "C:\\Users")], to: "путь") == "C:\\Users")
    }

    // MARK: - Регистр найденного фрагмента (R4, интеграция с applyCase)

    @Test("строчная замена подстраивается под ВЕРХНИЙ фрагмент")
    func lowercaseReplacementFollowsUppercaseMatch() throws {
        #expect(try apply([entry("тест", "проверка")], to: "ТЕСТ") == "ПРОВЕРКА")
    }

    @Test("строчная замена подстраивается под фрагмент с заглавной")
    func lowercaseReplacementFollowsCapitalizedMatch() throws {
        #expect(try apply([entry("тест", "проверка")], to: "Тест связи") == "Проверка связи")
    }

    @Test("поиск регистронезависим (R3)")
    func matchingIsCaseInsensitive() throws {
        #expect(try apply([entry("Кот", "Пёс")], to: "кот") == "Пёс")
    }

    // MARK: - Нормализация текста до сопоставления (Pitfalls 7 и 9)

    @Test("составной символ находится записью в предкомпозиции (NFC)")
    func decomposedTextIsMatched() throws {
        // «cafe» + U+0301 и «café» равны для Swift, но не для NSRegularExpression:
        // без NFC по обе стороны совпадения не будет.
        #expect(try apply([entry("café", "кафе")], to: "cafe\u{0301} рядом") == "кафе рядом")
    }

    @Test("неразрывный пробел не рвёт многословную запись")
    func nonBreakingSpaceIsMatched() throws {
        let result = try apply([entry("super whisper", "Superwhisper")], to: "use super\u{00A0}whisper now")
        #expect(result == "use Superwhisper now")
    }

    @Test("составные символы и эмодзи не рвутся заменой")
    func emojiSurvivesReplacement() throws {
        let result = try apply([entry("кот", "пёс")], to: "семья 👨‍👩‍👧‍👦 тут кот")
        #expect(result == "семья 👨‍👩‍👧‍👦 тут пёс")
    }

    @Test("эмодзи внутри самой замены доходит до текста целиком")
    func emojiInsideReplacementSurvives() throws {
        #expect(try apply([entry("семья", "👨‍👩‍👧‍👦")], to: "моя семья тут") == "моя 👨‍👩‍👧‍👦 тут")
    }

    // MARK: - Типографский апостроф

    @Test("запись с прямым апострофом находит типографский")
    func typographicApostropheIsMatched() throws {
        #expect(try apply([entry("don't", "do not")], to: "please don’t") == "please do not")
    }

    @Test("типографский апостроф вне совпадения остаётся нетронутым")
    func typographicApostropheOutsideMatchIsPreserved() throws {
        // Выпрямление апострофа — приём сопоставления, а не правка текста: символ, не попавший
        // ни в одно совпадение, обязан дойти до пользователя ровно таким, каким был.
        #expect(try apply([entry("worry", "беспокойся")], to: "don’t worry") == "don’t беспокойся")
    }

    // MARK: - Пустой результат компиляции (R10, R29)

    @Test("пустой словарь не компилируется")
    func emptyVocabularyDoesNotCompile() {
        // Пустой паттерн вместо `nil` совпал бы с чем угодно — это была бы порча текста.
        #expect(VocabularyLogic.compile([]) == nil)
    }

    @Test("словарь из одних невалидных записей не компилируется (R29)")
    func vocabularyOfInvalidEntriesDoesNotCompile() {
        let entries = [entry("", "пёс"), entry("   ", "пёс"), entry("\u{00A0}", "пёс")]
        #expect(VocabularyLogic.compile(entries) == nil)
    }

    @Test("невалидная запись не мешает валидным (R29)")
    func invalidEntryDoesNotDisableTheRest() throws {
        #expect(try apply([entry("   ", "пёс"), entry("кот", "пёс")], to: "кот") == "пёс")
    }

    // MARK: - Текст, к которому нечего применять

    @Test("пустой текст остаётся пустым")
    func emptyTextStaysEmpty() throws {
        #expect(try apply([entry("кот", "пёс")], to: "") == "")
    }

    @Test("текст без совпадений не меняется по существу")
    func textWithoutMatchesIsUnchanged() throws {
        #expect(try apply([entry("кот", "пёс")], to: "здесь только собака") == "здесь только собака")
    }

    // MARK: - Повторы по ключу (R2)

    @Test("Повтор по ключу схлопывается в одну запись: содержимое последней, место и личность первой")
    func duplicateCollapsesIntoOneEntry() throws {
        let first = VocabularyEntry(
            word: "OpenAI",
            replacement: "первая",
            createdAt: Date(timeIntervalSince1970: 1_000),
            source: .manual
        )
        let second = VocabularyEntry(word: "openai", replacement: "вторая", source: .imported)

        let collapsed = VocabularyLogic.collapsingDuplicates([first, entry("Kekoso", "Кекосо"), second])

        // Место первой: словарь — это список на экране, и запись не должна прыгать от
        // постороннего действия.
        #expect(collapsed.map(\.replacement) == ["вторая", "Кекосо"])

        let survivor = try #require(collapsed.first)
        #expect(survivor.word == "openai")
        #expect(survivor.id == first.id)
        #expect(survivor.createdAt == first.createdAt)
        #expect(survivor.source == .manual)
    }

    @Test("Схлопывание оставляет ту запись, которую применяет компиляция")
    func collapsingKeepsTheEntryDictationApplies() throws {
        // Смысл функции целиком: показанное человеку и применяемое к тексту обязаны
        // сойтись на одной записи, а не расходиться по правилу «первая против последней».
        let duplicated = [entry("OpenAI", "первая"), entry("openai", "вторая")]

        let beforeCollapse = try apply(duplicated, to: "тут openai внутри")
        let collapsed = VocabularyLogic.collapsingDuplicates(duplicated)

        #expect(collapsed.count == 1)
        #expect(beforeCollapse == "тут вторая внутри")
        #expect(try apply(collapsed, to: "тут openai внутри") == beforeCollapse)
    }

    @Test("Повтор узнаётся по ключу словаря: регистр и вид пробела значения не имеют (R2)")
    func duplicateIsRecognisedByMatchKey() {
        let entries = [entry("super whisper", "первая"), entry("Super\u{00A0}Whisper", "вторая")]

        let collapsed = VocabularyLogic.collapsingDuplicates(entries)

        #expect(collapsed.count == 1)
        #expect(collapsed.first?.replacement == "вторая")
    }

    @Test("Словарь без повторов проходит схлопывание нетронутым")
    func vocabularyWithoutDuplicatesIsUntouched() {
        let entries = [entry("кот", "пёс"), entry("кит", "слон")]

        #expect(VocabularyLogic.collapsingDuplicates(entries) == entries)
        #expect(VocabularyLogic.duplicateCollapse(of: entries).collapsedCount == 0)
    }

    @Test("Схлопывание называет число исчезнувших записей: о них обязан узнать не только лог")
    func collapseReportsHowManyEntriesVanished() {
        // Число нужно экрану: схлопывание идёт на каждом чтении молча, а первая же посторонняя
        // правка зовёт `replaceAll` с уже урезанным списком и стирает перекрытую строку из файла
        // навсегда. Пока о ней знал один лог, человек об этом узнать не мог.
        let entries = [
            entry("OpenAI", "первая"),
            entry("openai", "вторая"),
            entry("Kekoso", "Кекосо"),
            entry("KEKOSO", "Кекосо!")
        ]

        let collapse = VocabularyLogic.duplicateCollapse(of: entries)

        #expect(collapse.collapsedCount == 2)
        #expect(collapse.entries.count == 2)
        // Обе точки входа — одно и то же схлопывание: разойдись они, экран считал бы потери
        // по одному правилу, а диктовка применяла словарь по другому.
        #expect(collapse.entries == VocabularyLogic.collapsingDuplicates(entries))
    }

    // MARK: - Компиляция отделена от применения (R30)

    @Test("один скомпилированный словарь переиспользуется на разных текстах (R30)")
    func compiledVocabularyIsReusable() throws {
        // Смысл разделения `compile`/`apply`: паттерн строится один раз и кэшируется, а в
        // горячий путь диктовки попадает только дешёвое применение.
        let compiled = try #require(VocabularyLogic.compile([entry("кот", "пёс")]))
        #expect(VocabularyLogic.apply(compiled, to: "кот") == "пёс")
        #expect(VocabularyLogic.apply(compiled, to: "снова кот") == "снова пёс")
    }
}
