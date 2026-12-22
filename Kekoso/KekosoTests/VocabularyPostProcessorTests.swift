//
//  VocabularyPostProcessorTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты постпроцессора словаря и композиции цепочки (R3, R28, R30, AC20).
///
/// Проверяется здесь не столько сама замена — она уже закрыта `VocabularyLogicTests`, —
/// сколько три свойства, за которые отвечает именно этот слой: цепочка применяется в
/// заданном порядке, пустой словарь не трогает текст вообще, а подмена словаря видна
/// диктовке целиком или не видна вовсе.
@Suite("Постпроцессор словаря и цепочка постобработки")
struct VocabularyPostProcessorTests {
    // MARK: - Помощники

    private func entry(_ word: String, _ replacement: String = "") -> VocabularyEntry {
        VocabularyEntry(word: word, replacement: replacement)
    }

    /// Процессор, помечающий текст своим следом. Нужен затем, что порядок применения нельзя
    /// доказать двумя настоящими процессорами: `TextPostProcessor` идемпотентен, а
    /// `VocabularyLogic.apply` нормализует текст внутри себя, поэтому на перевёрнутой цепочке
    /// они дают тот же результат (замерено). След же переставляется вместе с процессорами.
    private nonisolated struct MarkingProcessor: TextPostProcessing {
        let mark: String

        func process(_ text: String) -> String { text + mark }
    }

    /// Процессор, запоминающий, что ему подали на вход. Позволяет спросить у настоящей
    /// цепочки главное: получил ли словарь **уже нормализованный** текст.
    private nonisolated final class SpyProcessor: TextPostProcessing, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: String?

        var received: String? {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }

        func process(_ text: String) -> String {
            lock.lock()
            storage = text
            lock.unlock()
            return text
        }
    }

    /// Потокобезопасная копилка результатов для проверки атомарности `reload`.
    private nonisolated final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: Set<String> = []

        var values: Set<String> {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }

        func add(_ value: String) {
            lock.lock()
            defer { lock.unlock() }
            storage.insert(value)
        }
    }

    // MARK: - Порядок в цепочке (R3, Pitfall 9)

    @Test("цепочка применяет процессоры слева направо")
    func compositeAppliesProcessorsInOrder() {
        let chain = CompositeTextPostProcessor([MarkingProcessor(mark: "1"), MarkingProcessor(mark: "2")])

        #expect(chain.process("x") == "x12")
    }

    @Test("словарь получает текст уже с нормализованными пробелами, а не сырую расшифровку")
    func vocabularyReceivesNormalisedText() {
        let spy = SpyProcessor()
        let chain = CompositeTextPostProcessor([TextPostProcessor(), spy])

        _ = chain.process(" use  super\u{00A0}whisper  now ")

        #expect(spy.received == "use super whisper now")
    }

    @Test("цепочка «пробелы → словарь» заменяет многословную запись через неразрывный пробел")
    func chainReplacesMultiWordEntryAcrossNonBreakingSpace() {
        let vocabulary = VocabularyPostProcessor(entries: [entry("super whisper", "Superwhisper")])
        let chain = CompositeTextPostProcessor([TextPostProcessor(), vocabulary])

        #expect(chain.process(" use  super\u{00A0}whisper  now ") == "use Superwhisper now")
    }

    @Test("пустая цепочка возвращает текст как есть")
    func emptyCompositeIsIdentity() {
        #expect(CompositeTextPostProcessor([]).process(" a  b ") == " a  b ")
    }

    // MARK: - Пустой словарь (R28, AC20)

    @Test("пустой словарь отдаёт ровно то, что дал предыдущий процессор, — до символа")
    func emptyVocabularyIsIdentity() {
        let vocabulary = VocabularyPostProcessor()

        // Ни трима, ни схлопывания пробелов: за пробелы отвечает соседний процессор,
        // и подменять его работу этот не имеет права.
        #expect(vocabulary.process("  привет   мир \u{00A0}") == "  привет   мир \u{00A0}")
        #expect(vocabulary.process("") == "")
    }

    @Test("словарь из одних невалидных записей ведёт себя как пустой (R29)")
    func invalidOnlyVocabularyIsIdentity() {
        let vocabulary = VocabularyPostProcessor(entries: [entry("   ", "нечто"), entry("", "иное")])

        #expect(vocabulary.process(" текст  без правок ") == " текст  без правок ")
    }

    @Test("цепочка с пустым словарём делает ровно то же, что нормализация пробелов")
    func chainWithEmptyVocabularyMatchesWhitespaceOnly() {
        let chain = CompositeTextPostProcessor([TextPostProcessor(), VocabularyPostProcessor()])

        #expect(chain.process(" привет   мир \n") == TextPostProcessor().process(" привет   мир \n"))
    }

    // MARK: - Подмена снимка (R28, R30)

    @Test("reload заменяет словарь целиком, а не дополняет прежний")
    func reloadReplacesWholeSnapshot() {
        let vocabulary = VocabularyPostProcessor(entries: [entry("кот", "пёс")])
        #expect(vocabulary.process("кот") == "пёс")

        vocabulary.reload(entries: [entry("рыба", "кит")])

        #expect(vocabulary.process("кот") == "кот")
        #expect(vocabulary.process("рыба") == "кит")
    }

    @Test("reload пустым списком возвращает процессор к тождеству")
    func reloadWithEmptyEntriesRestoresIdentity() {
        let vocabulary = VocabularyPostProcessor(entries: [entry("кот", "пёс")])

        vocabulary.reload(entries: [])

        #expect(vocabulary.process("  кот  ") == "  кот  ")
    }

    /// Импорт словаря идёт с экрана словаря, диктовка — со своего пути, и совпасть во времени
    /// они могут. Требование простое: каждая фраза видит какой-то один словарь целиком.
    /// Промежуточных состояний («старый уже снят, новый ещё не собран») быть не должно —
    /// именно поэтому снимок подменяется одной записью под замком, а не собирается на месте.
    @Test("подмена словаря во время работы не даёт наполовину применённого словаря")
    func reloadIsAtomicUnderConcurrency() {
        let before = [entry("кот", "пёс")]
        let after = [entry("кот", "волк")]
        let vocabulary = VocabularyPostProcessor(entries: before)
        let results = ResultBox()

        DispatchQueue.concurrentPerform(iterations: 400) { iteration in
            if iteration.isMultiple(of: 4) {
                vocabulary.reload(entries: iteration.isMultiple(of: 8) ? after : before)
            } else {
                results.add(vocabulary.process("кот"))
            }
        }

        let observed = results.values
        #expect(!observed.isEmpty)
        #expect(observed.isSubset(of: ["пёс", "волк"]), "наблюдалось промежуточное состояние: \(observed)")
    }
}
