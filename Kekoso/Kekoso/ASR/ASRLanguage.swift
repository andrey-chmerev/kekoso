//
//  ASRLanguage.swift
//  Kekoso
//

import Foundation

/// Язык распознаваемой речи — код, а не перечисление из двух кейсов.
///
/// Раньше здесь был `enum { case russian, english }`, и это ограничение было не про модели, а
/// про наш собственный тип: Whisper понимает сотню языков, Parakeet v3 — двадцать пять, а
/// человек мог попросить только русский или английский. Каждый новый язык стоил бы правки
/// четырёх `switch`-ей в разных слоях (`WhisperDecodingLogic`, оба FluidAudio-адаптера,
/// `LanguageCode`), и именно поэтому их никто не правил.
///
/// Код — по ISO 639-1 там, где он есть, и по ISO 639-3 там, где его нет (кантонский `yue`,
/// гавайский `haw`): это ровно те коды, которыми языки называют и Whisper
/// (`Constants.languages`), и FluidAudio (`Language.rawValue`), поэтому соответствие движку —
/// не таблица, а прямая подстановка. Список известных кодов и их английские имена живут в
/// `ASRLanguageCatalogue` — здесь только сам тип.
///
/// `nonisolated`: значение без побочных эффектов, создаётся внутри движков-акторов (не
/// MainActor) — по той же причине, что `Segment` и `Transcript` в `ASREngine.swift`.
nonisolated struct ASRLanguage: Sendable, Equatable, Hashable, Identifiable, Codable {
    /// Код языка в нижнем регистре, например `"ru"`, `"de"`, `"yue"`.
    let code: String

    var id: String { code }

    /// Регистр приводится здесь, а не на каждой стороне сравнения: код приходит и из настроек
    /// (`AppPreferences`), и из аргументов MCP-инструмента, и из файла очереди — три источника,
    /// в двух из которых его пишет не наш код.
    init(code: String) {
        self.code = code.lowercased()
    }

    /// Имя языка на языке интерфейса, например «German» или «немецкий». Неизвестный каталогу
    /// код показывается самим кодом в верхнем регистре — честнее, чем пустая строка.
    var displayName: String {
        ASRLanguageCatalogue.entry(for: self)?.displayName ?? code.uppercased()
    }
}

/// Языки, на которые ссылается код напрямую. Не список поддерживаемого — тот в
/// `ASRLanguageCatalogue`; здесь только имена для читаемости вызовов и тестов.
nonisolated extension ASRLanguage {
    static let english = ASRLanguage(code: "en")
    static let russian = ASRLanguage(code: "ru")
}
