//
//  AppLanguageModifier.swift
//  Kekoso
//

import SwiftUI

/// Ставит выбранный язык интерфейса всему поддереву и держит его живым к смене настройки.
///
/// Один модификатор на сцену — тем же приёмом, что `adaptiveColorScheme()` для темы, и по
/// той же причине: язык, как и тема, обязан доезжать до уже открытых окон, а не ждать
/// перезапуска. Человек, переключивший язык в настройках, видит результат в том же окне, в
/// котором переключал, — иначе он решит, что настройка не работает.
///
/// Работает это так. `Text("Language")` в SwiftUI — не строка, а `LocalizedStringKey`: перед
/// показом SwiftUI сам ищет перевод в бандле по локали окружения. Подменить локаль окружения
/// достаточно, чтобы перевелись все подписи всех вьюх поддерева, — ни одну из них трогать не
/// нужно.
///
/// `.id(language)` рядом — не перестраховка. Часть текстов Kekoso рождается вне вьюх, в
/// `…Logic`-типах, и приходит в `Text` уже готовым `String` через `Localized.text(_:)`. Такая
/// вьюха локаль окружения не читает, а значит, SwiftUI не считает её устаревшей при смене
/// локали и оставит на экране прежний язык. Пересоздание поддерева по смене языка снимает
/// вопрос целиком; цена — сброшенный ввод и позиция прокрутки, но платится она только в
/// момент осознанной смены языка.
///
/// Сигнал о смене — `UserDefaults.didChangeNotification`, тот же, которым пользуется тема:
/// источник истины у языка один (`AppPreferences.interfaceLanguage`), и менять его вправе не
/// только пикер, но и `defaults write` или вторая копия приложения.
private struct AppLanguageModifier: ViewModifier {
    @State private var language = Localized.language

    func body(content: Content) -> some View {
        content
            .environment(\.locale, language.locale)
            .id(language)
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
                let current = Localized.language
                guard current != language else { return }
                language = current
            }
    }
}

extension View {
    /// Применяет к поддереву язык интерфейса из настроек (`Configuration → Application →
    /// Language`). Вешается на корень каждой сцены: окна, онбординга, меню-бара и панели
    /// записи — у каждого своё дерево, и общего предка, на который хватило бы одного вызова,
    /// у них нет.
    func appLanguage() -> some View {
        modifier(AppLanguageModifier())
    }
}
