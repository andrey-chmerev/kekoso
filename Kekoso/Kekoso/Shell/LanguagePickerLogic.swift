//
//  LanguagePickerLogic.swift
//  Kekoso
//

import Foundation

/// Что показывает пикер языка и что он находит по набранному запросу.
///
/// Отдельно от `LanguagePickerView` и `nonisolated`, потому что весь смысл пикера — в отборе:
/// список из сотни языков без поиска бесполезен, а поиск, который не находит «deutsch» или
/// «ru», хуже отсутствия поиска. Проверяется это тестами, а не прокруткой меню руками.
nonisolated enum LanguagePickerLogic {
    /// Строка списка: язык либо `Auto`.
    struct Option: Equatable, Identifiable {
        /// `nil` — «определить автоматически»: то же значение, которое уходит в движок
        /// подсказкой языка, поэтому отдельного кейса «авто» здесь нет.
        let language: ASRLanguage?
        let title: String
        /// Код языка рядом с именем — им же язык называют модели и MCP-аргумент, и он
        /// разводит похожие имена (Norwegian и Norwegian Nynorsk).
        let code: String?

        var id: String { language?.code ?? "auto" }
    }

    /// Подпись строки «определить автоматически». Одна на все пикеры: та же формулировка
    /// стоит и в карточке модели, и в строке очереди.
    ///
    /// `var`, а не `let`: перевод зависит от языка интерфейса, а тот меняется без перезапуска.
    static var autoTitle: String { Localized.text("Auto") }

    /// Подпись выбранного значения — то, что человек видит на кнопке пикера, не открывая его.
    static func title(for language: ASRLanguage?) -> String {
        language?.displayName ?? autoTitle
    }

    /// Строки списка по запросу.
    ///
    /// Порядок отбора: сначала совпадения с начала имени, потом совпадения внутри имени —
    /// набравший «ru» ждёт «Russian» первым, а не «Belarusian». Внутри каждой группы —
    /// алфавитный порядок языка интерфейса, чтобы список не прыгал при доборе букв и читался
    /// как алфавит: в японском интерфейсе английский алфавитный порядок был бы случайным.
    ///
    /// `Auto` живёт по тем же правилам, что и языки: пустой запрос — первой строкой, непустой —
    /// только если сам ищется. Держать её приколоченной к верху при активном поиске значило бы
    /// показывать строку, которая запросу не отвечает.
    ///
    /// `includesAuto` (REV-33, default `true`) — у цели перевода `Auto` не имеет смысла:
    /// перевести «на определить автоматически» невозможно, и строка, которая ничего не делает
    /// по нажатию, читается как поломка пикера, а не как ограничение. `false` убирает `Auto`
    /// из списка целиком, а не просто делает её неактивной.
    static func options(for languages: [ASRLanguage], query: String = "", includesAuto: Bool = true) -> [Option] {
        let entries = sorted(ASRLanguageCatalogue.entries(for: languages))
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        guard !needle.isEmpty else {
            let base = entries.map(option(for:))
            return includesAuto ? [autoOption] + base : base
        }

        var prefixed: [Option] = []
        var contained: [Option] = []

        if includesAuto, let isPrefix = match(autoTitle, needle: needle) {
            append(autoOption, isPrefix: isPrefix, to: &prefixed, or: &contained)
        }
        for entry in entries {
            let isPrefix = match(
                entry.displayName,
                code: entry.code,
                native: entry.nativeName,
                english: entry.englishName,
                needle: needle
            )
            guard let isPrefix else { continue }
            append(option(for: entry), isPrefix: isPrefix, to: &prefixed, or: &contained)
        }
        return prefixed + contained
    }

    private static func append(
        _ option: Option,
        isPrefix: Bool,
        to prefixed: inout [Option],
        or contained: inout [Option]
    ) {
        if isPrefix {
            prefixed.append(option)
        } else {
            contained.append(option)
        }
    }

    private static let autoOption = Option(language: nil, title: autoTitle, code: nil)

    private static func option(for entry: ASRLanguageCatalogue.Entry) -> Option {
        Option(language: entry.language, title: entry.displayName, code: entry.code)
    }

    /// Каталог в алфавитном порядке языка интерфейса. Сравнение — локализованное: в немецком
    /// «Ö» стоит рядом с «O», а не в конце списка, и решать это должен ICU, а не порядок
    /// кодовых точек.
    private static func sorted(_ entries: [ASRLanguageCatalogue.Entry]) -> [ASRLanguageCatalogue.Entry] {
        let locale = Localized.locale
        return entries.sorted { first, second in
            let order = first.displayName.compare(
                second.displayName,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: nil,
                locale: locale
            )
            return order == .orderedAscending
        }
    }

    /// Совпадение имени, кода или самоназвания с запросом: `true` — с начала, `false` —
    /// внутри, `nil` — не совпало вовсе. Код сравнивается только префиксом: «en» обязано
    /// находить English, но «a» не должно поднимать наверх каждый язык с «a» в коде.
    ///
    /// Английское имя ищется наравне с показанным даже в неанглийском интерфейсе: коды и
    /// английские названия языков — общий язык документации моделей, и человек, пришедший из
    /// карточки Whisper, набирает «Japanese», а не «日本語».
    private static func match(
        _ name: String,
        code: String? = nil,
        native: String? = nil,
        english: String? = nil,
        needle: String
    ) -> Bool? {
        let haystacks = [name.lowercased(), native?.lowercased(), english?.lowercased()].compactMap { $0 }
        if haystacks.contains(where: { $0.hasPrefix(needle) }) { return true }
        if let code, code.hasPrefix(needle) { return true }
        if haystacks.contains(where: { $0.contains(needle) }) { return false }
        return nil
    }
}
