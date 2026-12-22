//
//  TextEncodingDetector.swift
//  Kekoso
//

import Foundation

/// Определение кодировки CSV-файла пользовательского словаря (R22).
///
/// Импортируемый файл приходит из чужого мира — Excel, «Блокнота», выгрузки из старой базы, —
/// и его кодировка нигде не объявлена. Гадать приходится всегда, поэтому важнее другое: любое
/// звено цепочки обязано уметь сказать «не знаю». Молча испорченный словарь хуже, чем честный
/// отказ с просьбой пересохранить файл (AC18) — испорченный пользователь заметит месяцы спустя,
/// когда диктовка начнёт подставлять кракозябры.
///
/// Порядок проб — от самого достоверного признака к самому слабому:
/// 1. BOM. Единственный случай, когда кодировка объявлена явно, — принимаем без оговорок,
///    только снимаем сам маркер: иначе первый заголовок CSV приезжает как `\u{FEFF}word`
///    и не совпадает ни с одной колонкой.
/// 2. UTF-8 без BOM. Многобайтовые последовательности UTF-8 самопроверяемы, поэтому успешное
///    декодирование — сильная улика. Не абсолютная: текст UTF-16 без BOM состоит из байтов
///    ниже 0x80 и потому «валиден» как UTF-8 (замер: «тест» в UTF-16LE = 42 04 35 04 41 04
///    42 04 читается как `B\u{04}5\u{04}A\u{04}B\u{04}`). Отсюда проверка на управляющие
///    символы — единственная, которой здесь достаточно: иероглифы и эмодзи в валидном UTF-8
///    отбраковывать нельзя.
/// 3. Системное определение `stringEncoding(for:)`. Его результату нельзя верить по одному
///    флагу `usedLossyConversion`: замер на этой машине — «café» в MacRoman (63 61 66 8E)
///    уверенно, с `usedLossyConversion == false`, опознаётся как windows-1257 и отдаёт «cafˇ».
///    Поэтому три условия сразу: не lossy, кодировка из короткого белого списка ожидаемого
///    (словарь для русско-английской диктовки не бывает вьетнамским) и правдоподобный текст.
/// 4. Windows-1251 — последняя проба и самая слабая: `String(data:encoding:.windowsCP1251)`
///    отказывает только на неопределённом байте 0x98, а на всём остальном охотно отдаёт мусор.
///    Поэтому её результат принимается лишь через критерий правдоподобия.
///
/// `nonisolated`: чистая функция без побочных эффектов, вызывается из фонового импорта словаря.
nonisolated enum TextEncodingDetector {
    /// Итог разбора. Два разных случая — два разных значения, а не `String?`: «не уверены»
    /// несёт причину для показа человеку, и схлопывать его с «пустой файл» нельзя.
    enum Outcome: Sendable, Equatable {
        /// Текст прочитан; `encoding` — кодировка, которой это удалось (для показа в UI импорта).
        case decoded(String, encoding: String.Encoding)
        /// Кодировку определить не удалось. `reason` — английская строка для показа человеку (AC18).
        case uncertain(reason: String)
    }

    /// Читает содержимое файла словаря.
    ///
    /// - Parameter data: сырые байты файла.
    /// - Returns: `.decoded` — текст и кодировка; `.uncertain` — причина, пригодная для показа.
    ///   Пустой файл — это пустой словарь, а не ошибка кодировки.
    static func decode(_ data: Data) -> Outcome {
        guard !data.isEmpty else { return .decoded("", encoding: .utf8) }

        if let outcome = decodeByByteOrderMark(data) {
            return outcome
        }

        if let text = String(data: data, encoding: .utf8), !hasControlNoise(text) {
            return .decoded(text, encoding: .utf8)
        }

        if let outcome = decodeByDetection(data) {
            return outcome
        }

        return decodeAsWindowsCP1251(data)
    }

    /// Читает файл «как получится», в обход критерия правдоподобия — путь, который человек
    /// выбирает сам, подтвердив импорт после предупреждения о неопознанной кодировке (AC18).
    ///
    /// Отдельная функция, а не флаг у `decode`, намеренно. `decode` — честный гейт: он
    /// отвечает на вопрос «можно ли доверять этому файлу», и ответ «нет» не должен зависеть
    /// от параметра. Здесь вопрос другой: «человек настоял, что удалось выжать?» Смешав их,
    /// мы получили бы функцию, чей отказ ничего не значит.
    ///
    /// Порядок проб тот же, что у `decode`, но без проверок правдоподобия и шума. `nil` —
    /// байты не читаются вообще ни одной из кодировок, и предлагать человеку нечего.
    static func decodeBestEffort(_ data: Data) -> String? {
        guard !data.isEmpty else { return "" }

        if case let .decoded(text, _) = decode(data) {
            return text
        }

        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8)
        }
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        return String(data: data, encoding: .windowsCP1251)
    }

    // MARK: - Звено 1: BOM

    /// Разбирает файл с объявленным BOM. `nil` — BOM нет, решает следующее звено.
    private static func decodeByByteOrderMark(_ data: Data) -> Outcome? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            guard let text = String(data: data.dropFirst(3), encoding: .utf8) else {
                return .uncertain(reason: Reason.brokenUTF8AfterMark)
            }
            return .decoded(text, encoding: .utf8)
        }

        if data.starts(with: [0xFF, 0xFE]) {
            return decodeUTF16(data.dropFirst(2), encoding: .utf16LittleEndian)
        }

        if data.starts(with: [0xFE, 0xFF]) {
            return decodeUTF16(data.dropFirst(2), encoding: .utf16BigEndian)
        }

        return nil
    }

    /// Проверка чётности здесь не педантизм: замер — `String(data:encoding:.utf16LittleEndian)`
    /// на нечётном числе байтов возвращает не `nil`, а пустую строку, то есть без этой проверки
    /// обрезанный файл молча превратился бы в пустой словарь.
    private static func decodeUTF16(_ body: Data, encoding: String.Encoding) -> Outcome {
        guard body.count.isMultiple(of: 2), let text = String(data: body, encoding: encoding) else {
            return .uncertain(reason: Reason.brokenUTF16AfterMark)
        }
        return .decoded(text, encoding: encoding)
    }

    // MARK: - Звено 3: системное определение

    /// Пробует системное определение кодировки. `nil` — система не опознала ничего,
    /// решает последнее звено.
    private static func decodeByDetection(_ data: Data) -> Outcome? {
        var converted: NSString?
        var usedLossyConversion: ObjCBool = false
        let rawEncoding = NSString.stringEncoding(
            for: data,
            encodingOptions: nil,
            convertedString: &converted,
            usedLossyConversion: &usedLossyConversion
        )

        guard rawEncoding != 0, let text = converted as String? else { return nil }

        if usedLossyConversion.boolValue {
            return .uncertain(reason: Reason.lossyConversion)
        }

        let encoding = String.Encoding(rawValue: rawEncoding)
        guard expectedEncodings.contains(encoding) else {
            return .uncertain(reason: Reason.unexpectedEncoding(ianaName(of: encoding)))
        }

        guard looksLikeText(text) else {
            return .uncertain(reason: Reason.notLikeText)
        }

        return .decoded(text, encoding: encoding)
    }

    /// Короткий белый список ожидаемого: словарь для диктовки на русском и английском.
    /// Опознанная экзотика («вьетнамская», «тайская», «балтийская») почти всегда означает
    /// не «файл действительно такой», а «мы не поняли файл».
    private static var expectedEncodings: Set<String.Encoding> {
        [
            .ascii,
            .utf8,
            .utf16,
            .utf16LittleEndian,
            .utf16BigEndian,
            .windowsCP1251,
            .macOSRoman,
            encoding(of: .KOI8_R),
            encoding(of: .isoLatinCyrillic),
            encoding(of: .macCyrillic)
        ]
    }

    private static func encoding(of cfEncoding: CFStringEncodings) -> String.Encoding {
        let raw = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEncoding.rawValue))
        return String.Encoding(rawValue: raw)
    }

    /// Имя кодировки для сообщения человеку берётся в IANA-виде («windows-1257»), а не через
    /// `String.localizedName(of:)`: последнее переводится на язык системы, а строки интерфейса
    /// у нас только английские.
    private static func ianaName(of encoding: String.Encoding) -> String {
        let cfEncoding = CFStringConvertNSStringEncodingToEncoding(encoding.rawValue)
        let ianaName = CFStringConvertEncodingToIANACharSetName(cfEncoding) as String?
        return ianaName ?? Localized.text("an unknown encoding")
    }

    // MARK: - Звено 4: Windows-1251

    private static func decodeAsWindowsCP1251(_ data: Data) -> Outcome {
        guard let text = String(data: data, encoding: .windowsCP1251), looksLikeText(text) else {
            return .uncertain(reason: Reason.notLikeText)
        }
        return .decoded(text, encoding: .windowsCP1251)
    }

    // MARK: - Критерий правдоподобия

    /// Доля «чужих» символов, после которой текст считается мусором. Порог, а не ноль:
    /// в живом словаре встречаются «№», «€» и стрелки, и отвергать из-за них весь файл незачем.
    private static var maxUnexpectedScalarRatio: Double { 0.1 }

    /// Управляющие символы (кроме табуляции и переводов строк) и `U+FFFD` — вернейший признак
    /// того, что байты прочитаны не той кодировкой: в тексте словаря их не бывает.
    private static func hasControlNoise(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            if scalar == "\t" || scalar == "\n" || scalar == "\r" { return false }
            return scalar.value < 0x20
                || scalar.value == 0x7F
                || (0x80...0x9F).contains(scalar.value)
                || scalar.value == 0xFFFD
        }
    }

    /// Похоже ли прочитанное на текст: нет управляющего шума и почти всё — буквы, цифры,
    /// пробелы и обычная пунктуация. Критерий намеренно грубый и объяснимый: он отсекает
    /// откровенный мусор («B\u{04}5\u{04}A\u{04}B\u{04}», «cafˇ»), а не оценивает язык.
    private static func looksLikeText(_ text: String) -> Bool {
        guard !hasControlNoise(text) else { return false }

        let scalars = Array(text.unicodeScalars)
        guard !scalars.isEmpty else { return true }

        let unexpected = scalars.filter { !isExpectedScalar($0) }.count
        return Double(unexpected) / Double(scalars.count) <= maxUnexpectedScalarRatio
    }

    private static func isExpectedScalar(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.letters.contains(scalar)
            || CharacterSet.decimalDigits.contains(scalar)
            || CharacterSet.whitespacesAndNewlines.contains(scalar)
            || CharacterSet.punctuationCharacters.contains(scalar)
    }

    // MARK: - Причины отказа

    /// Строки для показа человеку (AC18) — на языке интерфейса. Каждая заканчивается
    /// действием: человеку нужна не констатация, а понимание, что делать с файлом.
    private enum Reason {
        static var brokenUTF8AfterMark: String {
            Localized.text("""
                The file starts with a UTF-8 byte order mark, but the bytes after it are not valid UTF-8. \
                Save the file as UTF-8 and import it again.
                """)
        }
        static var brokenUTF16AfterMark: String {
            Localized.text("""
                The file starts with a UTF-16 byte order mark, but the bytes after it are not valid UTF-16. \
                Save the file as UTF-8 and import it again.
                """)
        }
        static var lossyConversion: String {
            Localized.text("""
                The text encoding of the file could not be determined: some characters would be replaced \
                or lost. Save the file as UTF-8 and import it again.
                """)
        }
        static var notLikeText: String {
            Localized.text("""
                The text encoding of the file could not be determined: the file does not read as text \
                in UTF-8 or Windows-1251. Save the file as UTF-8 and import it again.
                """)
        }

        static func unexpectedEncoding(_ name: String) -> String {
            Localized.text("""
                The file looks like \(name) text, which is not an encoding expected for a dictionary. \
                Save the file as UTF-8 and import it again.
                """)
        }
    }
}
