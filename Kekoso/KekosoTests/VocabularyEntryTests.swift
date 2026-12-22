//
//  VocabularyEntryTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

@Suite("Запись словаря (VocabularyEntry)")
struct VocabularyEntryTests {
    // MARK: - Кодирование

    @Test("Запись кодируется и декодируется без потерь")
    func encodesAndDecodesLosslessly() throws {
        let entry = VocabularyEntry(
            id: UUID(uuidString: "6C1F0B62-0F5B-4C7E-9D2E-2A1B3C4D5E6F") ?? UUID(),
            word: "super whisper",
            replacement: "Superwhisper",
            createdAt: Date(timeIntervalSinceReferenceDate: 800_000.5),
            source: .imported
        )

        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(VocabularyEntry.self, from: data)

        #expect(decoded == entry)
        #expect(decoded.source == .imported)
    }

    @Test("Запись без поля source в JSON читается — старые файлы не теряются")
    func decodesLegacyRecordWithoutSource() throws {
        let json = """
        {"id":"6C1F0B62-0F5B-4C7E-9D2E-2A1B3C4D5E6F","word":"OpenAI",\
        "replacement":"","createdAt":800000.5}
        """
        // Предусловие: в JSON действительно нет ключа source — иначе тест проверял бы не то.
        #expect(!json.contains("source"))

        let decoded = try JSONDecoder().decode(VocabularyEntry.self, from: Data(json.utf8))

        #expect(decoded.word == "OpenAI")
        #expect(decoded.source == nil)
        #expect(decoded.isTerm)
    }

    // MARK: - Ключ уникальности (R2)

    @Test("matchKey у «OpenAI», «openai» и «  OpenAI  » совпадает")
    func matchKeyIgnoresCaseAndEdgeWhitespace() {
        let plain = VocabularyEntry(word: "OpenAI")
        let lowercased = VocabularyEntry(word: "openai")
        let padded = VocabularyEntry(word: "  OpenAI  ")

        // Предусловие: исходные строки различны, совпадение обеспечивает именно нормализация.
        #expect(plain.word != lowercased.word)
        #expect(plain.word != padded.word)

        #expect(plain.matchKey == lowercased.matchKey)
        #expect(plain.matchKey == padded.matchKey)
        #expect(plain.matchKey == "openai")
    }

    @Test("matchKey у «super whisper» и «super\\u{00A0}whisper» совпадает (Pitfall 9)")
    func matchKeyCollapsesNonBreakingSpace() {
        let ordinary = VocabularyEntry(word: "super whisper")
        let nonBreaking = VocabularyEntry(word: "super\u{00A0}whisper")

        // Предусловие: неразрывный пробел — другой символ, иначе тест был бы тавтологией.
        #expect(ordinary.word != nonBreaking.word)

        #expect(ordinary.matchKey == nonBreaking.matchKey)
        #expect(nonBreaking.normalizedWord == "super whisper")
    }

    @Test("matchKey схлопывает внутренние повторы пробелов и переводы строк")
    func matchKeyCollapsesRepeatedWhitespace() {
        let messy = VocabularyEntry(word: "\tsuper \u{00A0} \n whisper\r\n")

        #expect(messy.matchKey == "super whisper")
    }

    @Test("NFC приводит «café» и «cafe»+U+0301 к одному ключу (Pitfall 7)")
    func matchKeyNormalizesToNFC() {
        let precomposed = VocabularyEntry(word: "caf\u{00E9}")
        let decomposed = VocabularyEntry(word: "cafe\u{0301}")

        // Предусловие: строки различаются по скалярам — Swift `==` их уравнивает,
        // а NSRegularExpression на этапе поиска уже нет, поэтому ключ обязан быть в NFC.
        #expect(precomposed.word.unicodeScalars.count != decomposed.word.unicodeScalars.count)

        #expect(precomposed.matchKey == decomposed.matchKey)
        #expect(decomposed.matchKey.unicodeScalars.count == 4)
    }

    @Test("Статическая нормализация доступна без записи — её зовёт парсер CSV")
    func exposesNormalizationWithoutEntry() {
        #expect(VocabularyEntry.matchKey(for: "  OpenAI  ") == "openai")
        #expect(VocabularyEntry.normalizedText(" super\u{00A0}whisper ") == "super whisper")
        #expect(VocabularyEntry.matchKey(for: "cafe\u{0301}") == VocabularyEntry.matchKey(for: "caf\u{00E9}"))
    }

    // MARK: - Валидность (R29)

    @Test("Запись с искомым из одних пробелов невалидна и не ломает соседние")
    func whitespaceOnlyWordIsInvalidAndIsolated() {
        let entries = [
            VocabularyEntry(word: "OpenAI"),
            VocabularyEntry(word: " \u{00A0}\t "),
            VocabularyEntry(word: "кот", replacement: "пёс")
        ]

        #expect(entries[1].isValid == false)

        let valid = entries.filter(\.isValid)
        #expect(valid.count == 2)
        #expect(valid.map(\.normalizedWord) == ["OpenAI", "кот"])
    }

    @Test("Пустое искомое невалидно, пустая замена — валидный термин (R1)")
    func emptyWordIsInvalidButEmptyReplacementIsATerm() {
        #expect(VocabularyEntry(word: "").isValid == false)

        let term = VocabularyEntry(word: "OpenAI", replacement: "   ")
        #expect(term.isValid)
        #expect(term.isTerm)
        #expect(VocabularyEntry(word: "кот", replacement: "пёс").isTerm == false)
    }

    // MARK: - Нормализованная копия

    @Test("normalized() чинит поля, но сохраняет id и дату создания")
    func normalizedCopyKeepsIdentity() {
        let entry = VocabularyEntry(
            word: "  super\u{00A0}whisper ",
            replacement: " Super\tWhisper ",
            createdAt: Date(timeIntervalSinceReferenceDate: 42),
            source: .manual
        )

        let normalized = entry.normalized()

        #expect(normalized.word == "super whisper")
        #expect(normalized.replacement == "Super Whisper")
        #expect(normalized.id == entry.id)
        #expect(normalized.createdAt == entry.createdAt)
        #expect(normalized.source == .manual)
    }
}
