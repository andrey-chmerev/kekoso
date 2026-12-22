//
//  ASRLanguageCatalogue.swift
//  Kekoso
//

import Foundation

/// Какие языки вообще существуют для Kekoso и какие из них понимает конкретная модель.
///
/// Единственное место со списком языков — иначе их стало бы три: один в пикере интерфейса,
/// второй в проверке кода перед подстановкой в Whisper, третий в подписи карточки модели, — и
/// разъехались бы они на первом же новом языке.
///
/// Имена в каталоге английские и захардкожены — это запас, а не подпись. Показывается
/// `displayName`: имя языка на языке интерфейса, взятое у `Locale`. Иначе список из ста
/// языков пришлось бы перевести десять раз руками — ровно ту работу, которую система уже
/// сделала и делает точнее (ICU знает, что «zh» по-японски «中国語»).
///
/// Английский хардкод остаётся страховкой: для устаревших кодов вроде `jw` ICU возвращает сам
/// код, и без запаса в пикере стояло бы «JW» вместо «Javanese». Родное самоназвание
/// (`nativeName`) участвует только в поиске — тот, кто ищет «deutsch» из японского
/// интерфейса, обязан найти немецкий.
nonisolated enum ASRLanguageCatalogue {
    /// Один язык каталога.
    struct Entry: Sendable, Equatable, Identifiable {
        let language: ASRLanguage
        /// Английское имя для интерфейса, например «German».
        let englishName: String

        var id: String { language.code }
        var code: String { language.code }

        /// Имя языка на языке интерфейса — то, что видит человек в пикере и в карточке модели.
        ///
        /// Английское имя из каталога — запасное: ICU не знает устаревших кодов Whisper
        /// (`jw`, `iw`) и возвращает на них сам код, а «JW» в списке языков — не имя.
        var displayName: String {
            let locale = Localized.locale
            guard let name = locale.localizedString(forLanguageCode: code),
                  name.caseInsensitiveCompare(code) != .orderedSame else {
                return englishName
            }
            return name
        }

        /// Самоназвание языка («Deutsch», «русский») — только для поиска, см. doc-комментарий
        /// типа. `nil`, если система не знает такого кода.
        var nativeName: String? {
            let locale = Locale(identifier: code)
            guard let name = locale.localizedString(forLanguageCode: code) else { return nil }
            // Для незнакомого кода ICU возвращает сам код — это не самоназвание, а эхо.
            return name.caseInsensitiveCompare(code) == .orderedSame ? nil : name
        }
    }

    /// Все языки, которые Kekoso умеет назвать, — девяносто девять языков Whisper. Самая
    /// многоязычная модель каталога задаёт потолок: язык, которого нет даже у неё, не понимает
    /// ни один из движков.
    ///
    /// Кантонского (`yue`) в списке нет, хотя `Constants.languages` в WhisperKit его называет:
    /// свой спецтокен он получил только в токенайзере large-v3, а в каталоге стоит и Whisper
    /// small — предложить ему `<|yue|>` значило бы подставить в промпт токен, которого у модели
    /// нет, и сорвать декодирование целиком. Автоопределение кантонской речи при этом работает
    /// как работало: список ограничивает выбор человека, а не саму модель.
    static let all: [Entry] = codes.map { Entry(language: ASRLanguage(code: $0.0), englishName: $0.1) }

    /// Языки Whisper — весь каталог: именно по нему он и составлен.
    static let whisper: [ASRLanguage] = all.map(\.language)

    /// Двадцать пять европейских языков Parakeet TDT v3 (карточка модели NVIDIA). Список
    /// перечислен здесь, а не выведен из `FluidAudio.Language`: тот перечисляет языки, для
    /// которых у библиотеки есть фильтр токенов по алфавиту (их тридцать), а не языки, которые
    /// понимает сама модель, — и подсказка на белорусском заставила бы модель отвечать тем,
    /// чего она не умеет.
    static let parakeetV3: [ASRLanguage] = [
        "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it",
        "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "ru", "uk"
    ].map(ASRLanguage.init(code:))

    /// Запись каталога по языку — `nil` для кода, которого в каталоге нет.
    static func entry(for language: ASRLanguage) -> Entry? {
        index[language.code]
    }

    /// Известен ли код каталогу. Точка проверки для всего, что приходит снаружи: сохранённые
    /// настройки, аргумент MCP-инструмента, файл очереди.
    static func language(forCode code: String?) -> ASRLanguage? {
        guard let code else { return nil }
        let candidate = ASRLanguage(code: code)
        return index[candidate.code] == nil ? nil : candidate
    }

    /// Записи для набора языков, в порядке каталога (английский алфавитный порядок имён),
    /// а не в порядке переданного массива: список моделей и пикер должны листаться одинаково.
    static func entries(for languages: [ASRLanguage]) -> [Entry] {
        let wanted = Set(languages.map(\.code))
        return all.filter { wanted.contains($0.code) }
    }

    private static let index: [String: Entry] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.code, $0) }
    )

    /// Пары «код — английское имя», отсортированные по имени: каталог в этом порядке и
    /// показывается, поэтому сортировка стоит один раз здесь, а не в каждом пикере.
    private static let codes: [(String, String)] = [
        ("af", "Afrikaans"), ("sq", "Albanian"), ("am", "Amharic"), ("ar", "Arabic"),
        ("hy", "Armenian"), ("as", "Assamese"), ("az", "Azerbaijani"), ("ba", "Bashkir"),
        ("eu", "Basque"), ("be", "Belarusian"), ("bn", "Bengali"), ("bs", "Bosnian"),
        ("br", "Breton"), ("bg", "Bulgarian"), ("my", "Burmese"), ("ca", "Catalan"),
        ("zh", "Chinese"), ("hr", "Croatian"), ("cs", "Czech"), ("da", "Danish"),
        ("nl", "Dutch"), ("en", "English"), ("et", "Estonian"),
        ("fo", "Faroese"), ("fi", "Finnish"), ("fr", "French"), ("gl", "Galician"),
        ("ka", "Georgian"), ("de", "German"), ("el", "Greek"), ("gu", "Gujarati"),
        ("ht", "Haitian Creole"), ("ha", "Hausa"), ("haw", "Hawaiian"), ("he", "Hebrew"),
        ("hi", "Hindi"), ("hu", "Hungarian"), ("is", "Icelandic"), ("id", "Indonesian"),
        ("it", "Italian"), ("ja", "Japanese"), ("jw", "Javanese"), ("kn", "Kannada"),
        ("kk", "Kazakh"), ("km", "Khmer"), ("ko", "Korean"), ("lo", "Lao"),
        ("la", "Latin"), ("lv", "Latvian"), ("ln", "Lingala"), ("lt", "Lithuanian"),
        ("lb", "Luxembourgish"), ("mk", "Macedonian"), ("mg", "Malagasy"), ("ms", "Malay"),
        ("ml", "Malayalam"), ("mt", "Maltese"), ("mi", "Maori"), ("mr", "Marathi"),
        ("mn", "Mongolian"), ("ne", "Nepali"), ("no", "Norwegian"), ("nn", "Norwegian Nynorsk"),
        ("oc", "Occitan"), ("ps", "Pashto"), ("fa", "Persian"), ("pl", "Polish"),
        ("pt", "Portuguese"), ("pa", "Punjabi"), ("ro", "Romanian"), ("ru", "Russian"),
        ("sa", "Sanskrit"), ("sr", "Serbian"), ("sn", "Shona"), ("sd", "Sindhi"),
        ("si", "Sinhala"), ("sk", "Slovak"), ("sl", "Slovenian"), ("so", "Somali"),
        ("es", "Spanish"), ("su", "Sundanese"), ("sw", "Swahili"), ("sv", "Swedish"),
        ("tl", "Tagalog"), ("tg", "Tajik"), ("ta", "Tamil"), ("tt", "Tatar"),
        ("te", "Telugu"), ("th", "Thai"), ("bo", "Tibetan"), ("tr", "Turkish"),
        ("tk", "Turkmen"), ("uk", "Ukrainian"), ("ur", "Urdu"), ("uz", "Uzbek"),
        ("vi", "Vietnamese"), ("cy", "Welsh"), ("yi", "Yiddish"), ("yo", "Yoruba")
    ]
}
