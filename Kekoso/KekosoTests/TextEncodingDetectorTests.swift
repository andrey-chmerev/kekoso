//
//  TextEncodingDetectorTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты определения кодировки импортируемого словаря (`TextEncodingDetector`, R22, AC16, AC18).
///
/// Данные задаются байтовыми литералами, а не через `String.data(using:)`: тест про кодировки,
/// который сам кодирует строки средствами Foundation, проверяет Foundation, а не нас. Байты
/// в литералах сняты замером на этой машине и записаны в комментариях рядом.
@Suite("Определение кодировки CSV (TextEncodingDetector)")
struct TextEncodingDetectorTests {
    private typealias Outcome = TextEncodingDetector.Outcome

    // MARK: - Хелперы

    private func decodedText(_ outcome: Outcome) -> String? {
        guard case .decoded(let text, _) = outcome else { return nil }
        return text
    }

    private func decodedEncoding(_ outcome: Outcome) -> String.Encoding? {
        guard case .decoded(_, let encoding) = outcome else { return nil }
        return encoding
    }

    private func uncertainReason(_ outcome: Outcome) -> String? {
        guard case .uncertain(let reason) = outcome else { return nil }
        return reason
    }

    // MARK: - Пустой вход

    @Test("пустой файл даёт пустую строку, а не отказ")
    func emptyDataGivesEmptyString() {
        #expect(TextEncodingDetector.decode(Data()) == .decoded("", encoding: .utf8))
    }

    // MARK: - BOM

    @Test("UTF-8 с BOM: первое поле — «word», а не «\u{FEFF}word» (Pitfall 2)")
    func utf8WithBOMDropsTheMark() throws {
        // EF BB BF + "word,слово" в UTF-8
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("word,слово".utf8)

        let outcome = TextEncodingDetector.decode(data)
        let text = try #require(decodedText(outcome))

        #expect(text == "word,слово")
        #expect(text.unicodeScalars.first != "\u{FEFF}")
        // Именно то, за чем гонится Pitfall 2: первый заголовок CSV не должен нести BOM.
        #expect(text.split(separator: ",").first == "word")
        #expect(decodedEncoding(outcome) == .utf8)
    }

    @Test("UTF-16LE с BOM читается")
    func utf16LittleEndianWithBOMIsRead() {
        // FF FE + "слово,word" в UTF-16LE
        let data = Data([
            0xFF, 0xFE,
            0x41, 0x04, 0x3B, 0x04, 0x3E, 0x04, 0x32, 0x04, 0x3E, 0x04,
            0x2C, 0x00, 0x77, 0x00, 0x6F, 0x00, 0x72, 0x00, 0x64, 0x00
        ])

        let outcome = TextEncodingDetector.decode(data)

        #expect(decodedText(outcome) == "слово,word")
        #expect(decodedText(outcome)?.unicodeScalars.first != "\u{FEFF}")
    }

    @Test("UTF-16BE с BOM читается")
    func utf16BigEndianWithBOMIsRead() {
        // FE FF + "слово,word" в UTF-16BE
        let data = Data([
            0xFE, 0xFF,
            0x04, 0x41, 0x04, 0x3B, 0x04, 0x3E, 0x04, 0x32, 0x04, 0x3E,
            0x00, 0x2C, 0x00, 0x77, 0x00, 0x6F, 0x00, 0x72, 0x00, 0x64
        ])

        let outcome = TextEncodingDetector.decode(data)

        #expect(decodedText(outcome) == "слово,word")
        #expect(decodedText(outcome)?.unicodeScalars.first != "\u{FEFF}")
    }

    @Test("BOM UTF-8 с невалидным хвостом даёт .uncertain")
    func brokenTailAfterUTF8BOMIsUncertain() {
        let data = Data([0xEF, 0xBB, 0xBF, 0xFF, 0xFF])

        #expect(uncertainReason(TextEncodingDetector.decode(data)) != nil)
    }

    @Test("BOM UTF-16 с нечётным хвостом даёт .uncertain, а не молча пустую строку")
    func oddTailAfterUTF16BOMIsUncertain() {
        // Замер: String(data:encoding:.utf16LittleEndian) на нечётной длине отдаёт не nil, а "",
        // то есть без явной проверки чётности файл молча превратился бы в пустой словарь.
        let data = Data([0xFF, 0xFE, 0x41])

        #expect(String(data: Data([0x41]), encoding: .utf16LittleEndian) == "")
        #expect(uncertainReason(TextEncodingDetector.decode(data)) != nil)
    }

    // MARK: - UTF-8 без BOM

    @Test("UTF-8 без BOM читается")
    func plainUTF8IsRead() {
        let outcome = TextEncodingDetector.decode(Data("word,слово".utf8))

        #expect(outcome == .decoded("word,слово", encoding: .utf8))
    }

    @Test("иероглифы и эмодзи в UTF-8 не считаются мусором")
    func exoticButValidUTF8IsRead() {
        // Критерий правдоподобия не должен бить по валидному UTF-8: он нужен только там,
        // где кодировка угадана, а не подтверждена самой структурой байтов.
        let outcome = TextEncodingDetector.decode(Data("词,汉字 🎉".utf8))

        #expect(decodedText(outcome) == "词,汉字 🎉")
    }

    @Test("табуляция и переводы строк не считаются мусором")
    func tabsAndNewlinesSurvive() {
        let outcome = TextEncodingDetector.decode(Data("word\tслово\r\nnext\tдальше\n".utf8))

        #expect(decodedText(outcome) == "word\tслово\r\nnext\tдальше\n")
    }

    // MARK: - Windows-1251 (AC16)

    @Test("кириллица в Windows-1251 читается без искажений (AC16)")
    func windowsCP1251CyrillicIsRead() {
        // "привет,мир\nкекосо,kekoso" в cp1251
        let data = Data([
            0xEF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2, 0x2C, 0xEC, 0xE8, 0xF0,
            0x0A,
            0xEA, 0xE5, 0xEA, 0xEE, 0xF1, 0xEE, 0x2C, 0x6B, 0x65, 0x6B, 0x6F, 0x73, 0x6F
        ])

        let outcome = TextEncodingDetector.decode(data)

        #expect(decodedText(outcome) == "привет,мир\nкекосо,kekoso")
        #expect(decodedEncoding(outcome) == .windowsCP1251)
    }

    // MARK: - .uncertain (AC18)

    @Test("UTF-16LE без BOM с кириллицей даёт .uncertain, а не «B5AB» из cp1251 (AC18)")
    func utf16LittleEndianWithoutBOMIsUncertain() throws {
        // "тест" в UTF-16LE без BOM. Ловушка двойная: эти байты одновременно валидный UTF-8
        // (все < 0x80) и валидный cp1251 — оба звена молча отдали бы «B5AB» с управляющими
        // символами между буквами.
        let data = Data([0x42, 0x04, 0x35, 0x04, 0x41, 0x04, 0x42, 0x04])

        #expect(String(data: data, encoding: .utf8) != nil, "премиса ловушки: UTF-8 не отказывает")
        #expect(String(data: data, encoding: .windowsCP1251) != nil, "премиса ловушки: cp1251 не отказывает")

        let outcome = TextEncodingDetector.decode(data)

        #expect(decodedText(outcome) == nil)
        let reason = try #require(uncertainReason(outcome))
        #expect(!reason.isEmpty)
    }

    @Test("частично обрезанный UTF-8 (usedLossyConversion) даёт .uncertain (AC18, Pitfall 3)")
    func lossyConversionIsUncertain() throws {
        // "привет" в UTF-8 без последнего байта: определение кодировки поднимает
        // usedLossyConversion и отдаёт «прив...» с U+FFFD — «почти правильный» результат,
        // который принимать нельзя.
        let data = Data([0xD0, 0xBF, 0xD1, 0x80, 0xD0, 0xB8, 0xD0, 0xB2, 0xD0, 0xB5, 0xD1])

        let outcome = TextEncodingDetector.decode(data)

        #expect(decodedText(outcome) == nil)
        let reason = try #require(uncertainReason(outcome))
        #expect(!reason.isEmpty)
    }

    @Test("MacRoman-«café», опознанный как windows-1257, даёт .uncertain, а не «cafˇ» (Pitfall 3)")
    func confidentlyWrongDetectionIsUncertain() {
        // Замер: stringEncoding(for:) уверенно (lossy == false!) считает эти байты windows-1257
        // и отдаёт «cafˇ». Один флаг lossy такие случаи не ловит.
        let data = Data([0x63, 0x61, 0x66, 0x8E])

        let outcome = TextEncodingDetector.decode(data)

        #expect(decodedText(outcome) == nil)
        #expect(decodedText(outcome) != "cafˇ")
    }

    @Test("причина отказа пригодна для показа человеку: непустая, английская, с подсказкой (AC18)")
    func uncertainReasonIsHumanReadableEnglish() throws {
        let inputs: [Data] = [
            Data([0x42, 0x04, 0x35, 0x04, 0x41, 0x04, 0x42, 0x04]),
            Data([0xD0, 0xBF, 0xD1, 0x80, 0xD0, 0xB8, 0xD0, 0xB2, 0xD0, 0xB5, 0xD1]),
            Data([0x63, 0x61, 0x66, 0x8E]),
            Data([0xEF, 0xBB, 0xBF, 0xFF, 0xFF]),
            Data([0xFF, 0xFE, 0x41])
        ]

        for data in inputs {
            let reason = try #require(uncertainReason(TextEncodingDetector.decode(data)))

            // Строки интерфейса в проекте только английские — кириллица в reason недопустима.
            let containsCyrillic = reason.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }

            #expect(reason.count > 20)
            #expect(!containsCyrillic)
            // Человеку нужна не констатация, а действие — куда пересохранить файл.
            #expect(reason.contains("UTF-8"))
        }
    }
    // MARK: - Чтение «как получится» по согласию человека (AC18)

    @Test("decodeBestEffort читает то, что decode честно отверг")
    func bestEffortReadsWhatDecodeRefused() {
        let data = Data("word,replacement\ncafé,coffee\n".utf8CompatibleMacRoman)

        // Предусловие: без согласия человека этот файл не читается — иначе тест ниже
        // проверял бы не тот путь.
        guard case .uncertain = TextEncodingDetector.decode(data) else {
            Issue.record("ожидалось .uncertain — вход подобран неверно")
            return
        }

        let guess = TextEncodingDetector.decodeBestEffort(data)

        #expect(guess != nil)
        #expect(guess?.contains("coffee") == true)
    }

    @Test("decodeBestEffort возвращает nil, когда байты не читаются вообще ничем")
    func bestEffortGivesUpOnUnreadableBytes() {
        // 0x98 не определён в cp1251, и как UTF-8 эти байты тоже не разбираются:
        // соглашаться человеку не на что.
        let data = Data([0x98, 0xFF])

        #expect(TextEncodingDetector.decodeBestEffort(data) == nil)
    }

    @Test("пустой файл читается «как получится» пустой строкой, а не отказом")
    func bestEffortOnEmptyDataIsEmptyString() {
        #expect(TextEncodingDetector.decodeBestEffort(Data()) == "")
    }

}

/// MacRoman-байты строки — вход, на котором `stringEncoding(for:)` уверенно ошибается
/// (опознаёт как iso-8859-14 при `usedLossyConversion == false`), поэтому файл и попадает
/// в `.uncertain`. Расширение, а не литерал байтов в тесте: так видно, что за текст
/// имеется в виду.
private extension String {
    var utf8CompatibleMacRoman: Data {
        data(using: .macOSRoman) ?? Data()
    }
}
