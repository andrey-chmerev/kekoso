//
//  Localized.swift
//  Kekoso
//

import Foundation

/// Доступ к переведённым строкам за пределами SwiftUI.
///
/// Внутри `body` перевод достаётся бесплатно: `Text("Auto")` — это `LocalizedStringKey`, и
/// SwiftUI сам ищет строку в бандле по локали окружения, которую ставит `.appLanguage()`.
/// Но добрая половина текстов Kekoso рождается вне вьюх — в `…Logic`-типах, в сообщениях об
/// ошибках, в пунктах меню AppKit, — и там строка уже `String`, мимо всякого окружения.
/// Этот тип — единственная дверь для таких строк.
///
/// Источник истины один — `AppPreferences.interfaceLanguage`; язык не кэшируется в
/// собственном поле намеренно. Копия настройки означала бы рассинхрон: настройку меняет и
/// пикер в Configuration, и `defaults write` мимо приложения, и вторая копия приложения, —
/// а перевод, застрявший на прежнем языке, человек увидит сразу. Чтение `UserDefaults`
/// стоит микросекунды и происходит на отрисовке строки, а не в аудиоцикле.
///
/// Кэшируются только `Bundle` по коду языка: их создание лезет на диск, а живут они до конца
/// процесса. Словарь закрыт замком — строки собираются и на главном потоке (вьюхи), и на
/// фоновых (очередь файлов, MCP-сервер).
nonisolated enum Localized {
    /// Бандлы локализаций, уже поднятые с диска.
    private static let cache = BundleCache()

    /// Язык, на котором приложение говорит прямо сейчас.
    ///
    /// Под тестами — всегда английский, независимо от языка машины. Полторы тысячи тестов
    /// проверяют тексты, которые собирают `…Logic`-типы, и написаны эти проверки по-английски:
    /// без этой оговорки прогон на машине с русской или японской системой падал бы целыми
    /// сьютами, ничего не сообщая о самом коде. Сама локализация проверяется не через это
    /// свойство, а через `text(_:language:)` и `resolved(preference:)`, где язык назван явно.
    static var language: AppLanguage {
        guard !runsUnderTests else { return .fallback }
        return resolved(preference: AppPreferences().interfaceLanguage)
    }

    /// Идёт ли прогон тестов. Переменная окружения ставится самим XCTest/Swift Testing и в
    /// работающем приложении не существует.
    private static let runsUnderTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Локаль текущего языка — для дат, чисел и длительностей.
    static var locale: Locale {
        language.locale
    }

    /// Бандл текущего языка — для мест, где строку достаёт не этот тип (например, `Text`
    /// с явным `bundle:`).
    static var bundle: Bundle {
        bundle(for: language)
    }

    /// Переведённая строка на текущем языке.
    ///
    /// Ключ — сам английский текст, включая интерполяции (`"Kekoso reads: \(list)"` даёт ключ
    /// `"Kekoso reads: %@"`): так же ключ выглядит у `Text` в SwiftUI, и один и тот же текст
    /// не разъедется на два ключа только оттого, что в одном месте он попал во вьюху, а в
    /// другом — в `String`.
    ///
    /// Параметр — `LocalizedStringResource`, а не `String.LocalizationValue`, ровно ради одного
    /// свойства: строки этого типа компилятор **извлекает сам**. Каталог `Localizable.xcstrings`
    /// собирается из того, что извлёк компилятор, и при `LocalizationValue` половина текстов
    /// приложения — все, что идут через эту функцию, — прошла бы мимо каталога незаметно: ни
    /// ошибки сборки, ни пустой строки на экране, просто английский текст на японском
    /// интерфейсе. Заодно компилятор сам подбирает спецификаторы формата (`%lld` для целых,
    /// `%@` для строк), которые иначе пришлось бы угадывать вручную и молча ошибаться.
    static func text(_ resource: LocalizedStringResource) -> String {
        text(resource, language: language)
    }

    /// Тот же перевод, но на явно названном языке — для тестов и для мест, где язык уже
    /// известен и перечитывать настройку незачем.
    static func text(_ resource: LocalizedStringResource, language: AppLanguage) -> String {
        // Строка без подстановок достаётся прямо из бандла языка — это в семьдесят с лишним
        // раз дешевле, чем `String(localized:)` (0,4 мкс против 28 мкс на замере 20 000
        // вызовов). Разница не теоретическая: подписи пересчитываются на каждой перерисовке
        // списка очереди, а прогон тестов на дорогом пути удлинялся с 15 до 25 секунд.
        //
        // `%` в ключе означает подстановку — там дешёвый путь не годится: аргументы живут
        // внутри `LocalizedStringResource` и достать их, чтобы подставить самим, нельзя.
        // Такие строки идут полным путём, и их меньшинство.
        let key = resource.key
        if !key.contains("%") {
            return bundle(for: language).localizedString(forKey: key, value: key, table: nil)
        }

        // Локаль подменяется, а бандл — нет: у ресурса он уже `Bundle.main`, а в нём лежат
        // все локализации сразу (`ja.lproj`, `de.lproj`, …). Само поле `bundle` к тому же
        // только для чтения.
        var resolved = resource
        resolved.locale = language.locale
        return String(localized: resolved)
    }

    /// Во что превращается настройка языка: выбранный язык — как есть, «как в системе» —
    /// в язык системы.
    static func resolved(preference: AppLanguage?) -> AppLanguage {
        preference ?? systemLanguage()
    }

    /// Язык, который система выбрала бы для приложения сама.
    ///
    /// Сопоставление отдано `Bundle.preferredLocalizations(from:forPreferences:)`, а не
    /// написано вручную: система знает, что `pt-BR` подходит к `pt`, `zh-Hans-CN` — к
    /// `zh-Hans`, а `zh-Hant` — ни к чему из нашего списка, и повторять эти правила самим
    /// значило бы завести второй, менее верный их вариант.
    static func systemLanguage(preferred: [String] = Locale.preferredLanguages) -> AppLanguage {
        let codes = AppLanguage.allCases.map(\.rawValue)
        let matched = Bundle.preferredLocalizations(from: codes, forPreferences: preferred).first
        guard let matched, let language = AppLanguage(rawValue: matched) else {
            return .fallback
        }
        return language
    }

    /// Бандл локализации. Папки языка в сборке может не оказаться (локализация ещё не
    /// собрана, ресурс выпал из таргета) — тогда возвращается `Bundle.main`, и человек
    /// увидит английские ключи вместо пустых строк.
    static func bundle(for language: AppLanguage) -> Bundle {
        cache.bundle(for: language)
    }

    /// Хранилище поднятых бандлов. Отдельным классом, а не статическим словарём, чтобы
    /// замок и словарь жили в одном месте и никто не мог обратиться к словарю мимо замка.
    private final class BundleCache: @unchecked Sendable {
        private let lock = NSLock()
        private var bundles: [AppLanguage: Bundle] = [:]

        func bundle(for language: AppLanguage) -> Bundle {
            lock.lock()
            defer { lock.unlock() }
            if let cached = bundles[language] {
                return cached
            }
            let resolved = Self.load(language) ?? .main
            bundles[language] = resolved
            return resolved
        }

        private static func load(_ language: AppLanguage) -> Bundle? {
            guard let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj") else {
                return nil
            }
            return Bundle(path: path)
        }
    }
}
