//
//  AppLanguage.swift
//  Kekoso
//

import Foundation

/// Язык интерфейса, на который переведено приложение.
///
/// Отдельный тип, а не голая строка с кодом: список переведённых языков — конечный и
/// известен на этапе сборки (каждому кейсу отвечает своя локализация в `Localizable
/// .xcstrings`), и заводить в настройках выбор языка, которого в бандле нет, нельзя —
/// человек выбрал бы пустоту и получил английский без объяснения.
///
/// Сырые значения — коды BCP-47 ровно в том написании, в котором Xcode кладёт локализации
/// в бандл (`de.lproj`, `zh-Hans.lproj`): по ним же строится `Bundle` в `Localized`, и
/// расхождение кода с именем папки означало бы молчаливый откат к английскому.
///
/// Португальский взят базовым кодом `pt`, а не `pt-BR`: система подбирает локализацию по
/// языку, когда точного региона в бандле нет, и один `pt` покрывает и Бразилию, и
/// Португалию — тогда как `pt-BR` оставил бы Португалию на английском.
///
/// Порядок кейсов задаёт порядок строк в пикере настроек: сначала латиница по алфавиту
/// самоназваний, затем кириллица, затем восточноазиатские — так же, как список языков
/// выглядит в System Settings.
nonisolated enum AppLanguage: String, CaseIterable, Sendable {
    case german = "de"
    case english = "en"
    case spanish = "es"
    case french = "fr"
    case italian = "it"
    case portuguese = "pt"
    case russian = "ru"
    case chineseSimplified = "zh-Hans"
    case japanese = "ja"
    case korean = "ko"

    /// Язык, на котором написаны ключи каталога и который получает человек, если система
    /// говорит на языке, которого у нас нет.
    static let fallback: AppLanguage = .english

    /// Подпись варианта в пикере — самоназвание языка, а не его перевод.
    ///
    /// Список языков во всём macOS написан на самих языках: человек, который ищет свой язык
    /// в чужом для него интерфейсе, узнаёт «Deutsch», но не узнает «German», написанное
    /// по-японски. По той же причине подписи не уходят в каталог переводов — они одинаковы
    /// на всех языках интерфейса.
    var title: String {
        switch self {
        case .german: return "Deutsch"
        case .english: return "English"
        case .spanish: return "Español"
        case .french: return "Français"
        case .italian: return "Italiano"
        case .portuguese: return "Português"
        case .russian: return "Русский"
        case .chineseSimplified: return "简体中文"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        }
    }

    /// Локаль языка — ею форматируются даты, числа и длительности, чтобы выбранный язык
    /// интерфейса не расходился с тем, как в нём принято писать «1 234,5» и «30 авг.».
    var locale: Locale {
        Locale(identifier: rawValue)
    }
}
