//
//  VocabularyCaseRule.swift
//  Kekoso
//

import Foundation

/// Правило регистра — расширение `VocabularyLogic`, объявленного в `VocabularyLogic.swift`.
///
/// `nonisolated` на расширении обязательно и не дублирует пометку самого `enum`: при
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` изоляция типа на расширение не
/// распространяется (см. `.planning/memory/conventions.md ## Изоляция акторов`).
nonisolated extension VocabularyLogic {
    /// Приводит замену к регистру найденного фрагмента (R4).
    ///
    /// Почему правило именно такое: бренды и термины — основной материал словаря, а они
    /// почти всегда несут заглавную («Superwhisper», «OpenAI», «iOS»). Раз пользователь
    /// уже написал замену со заглавной, значит регистр для него значим — такая замена
    /// вставляется дословно и не подстраивается ни подо что (AC2). Полностью строчная
    /// замена, наоборот, выглядит как обычное слово, и подстройка под найденный фрагмент
    /// спасает от «ТЕСТ» → «проверка» посреди фразы капслоком (AC3).
    ///
    /// Известное ограничение v1 (Pitfall 16): правило не отличает структурную капитализацию
    /// начала предложения от осознанно строчного ввода, поэтому запись «… → openai»
    /// в начале предложения даст «Openai». Компромисс принят сознательно: подавляющее
    /// большинство брендов содержат заглавную и идут по ветке дословной вставки.
    ///
    /// - Parameters:
    ///   - matched: фрагмент исходного текста, на котором сработало искомое (регистр
    ///     произвольный — поиск регистронезависимый).
    ///   - replacement: замена ровно в том виде, в каком её задал пользователь.
    /// - Returns: строку для вставки вместо `matched`.
    static func applyCase(matched: String, replacement: String) -> String {
        // Есть заглавная — регистр задан пользователем осознанно, ничего не трогаем.
        guard !replacement.contains(where: { $0.isUppercase }) else { return replacement }

        // Цифры и пунктуация регистра не имеют: «123» не должен считаться ВЕРХНИМ,
        // иначе наивная проверка `matched == matched.uppercased()` уводит замену в капслок.
        let casedCharacters = matched.filter(\.isCased)
        guard let firstCased = casedCharacters.first else { return replacement }

        if casedCharacters.allSatisfy(\.isUppercase) {
            // Фрагмент из одной заглавной буквы («Я») тоже попадает сюда: неоднозначность
            // «ВЕРХНИЙ или Первая заглавная» разрешена в пользу более простого правила.
            return replacement.uppercased()
        }

        if firstCased.isUppercase {
            // Только первая буква: «Тест» → «Проверка связи», а не «Проверка Связи»,
            // поэтому `.capitalized` здесь не годится.
            return replacement.prefix(1).uppercased() + replacement.dropFirst()
        }

        return replacement
    }
}
